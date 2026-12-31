import AppKit
import Foundation

struct KnowledgeCollection: Decodable, Identifiable, Sendable {
    struct File: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let passages: Int
    }
    let id: String
    let name: String
    let project: UUID?
    let files: [File]
}

struct KnowledgeHit: Codable, Sendable {
    let fileID: String
    let name: String
    let page: Int?
    let start: Int
    let text: String
    var label: String { name + (page.map { " · Page \($0)" } ?? "") }
}

/// Only the local owner worker accepts library mutations and attachment bytes.
/// No document text, credentials or questions cross the process argument list.
struct KnowledgeWorker: Sendable {
    let root: URL
    let python: URL
    let runtime: URL

    var ready: Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent("Search-1/.ready").path) }

    struct Source: Encodable, Sendable {
        struct Part: Encodable, Sendable { let start: Int; let end: Int; let page: Int? }
        let attachment: ChatAttachment
        let parts: [Part]

        init(_ file: ChatAttachment) throws {
            guard file.kind == .document, file.pdf?.needsReview != true else {
                throw ChatFailure("Check the file text before saving it.")
            }
            attachment = file
            parts = DocumentPassage.pages(file).flatMap { $0.chunks(in: file) }.map {
                Part(start: $0.bytes.lowerBound, end: $0.bytes.upperBound, page: $0.page)
            }
        }
    }

    struct Request: Encodable, Sendable {
        let op: String
        var name: String?
        var collection: String?
        var file: String?
        var project: UUID?
        var sources: [Source]?
        var query: String?
    }

    struct Reply: Decodable, Sendable {
        var error: String?
        var collections: [KnowledgeCollection]?
        var attachment: ChatAttachment?
        var hits: [KnowledgeHit]?
    }

    func run(_ request: Request) async throws -> Reply {
        try Task.checkCancellation()
        let setup = request.op == "setup"
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = python
        let script = runtime.appendingPathComponent(setup ? "setup_search.py" : "knowledge.py")
        process.arguments = ["-IBu", script.path] + (setup ? [] : [root.path])
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                               "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": NSTemporaryDirectory(),
                               "LANG": "en_US.UTF-8"]
        let bytes = setup ? Data() : try JSONEncoder().encode(request)
        try process.run()
        return try await withTaskCancellationHandler {
            let writer = input.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            do {
                try writer.write(contentsOf: bytes)
                try writer.close()
            } catch {
                try? writer.close()
                if process.isRunning { process.terminate() }
                throw ChatFailure("Local search stopped. Try again.")
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try Task.checkCancellation()
            if setup {
                guard process.terminationStatus == 0, ready else {
                    throw ChatFailure("Search setup failed. Check your connection and free disk space, then try again.")
                }
                return Reply()
            }
            guard process.terminationStatus == 0, let result = try? JSONDecoder().decode(Reply.self, from: data) else {
                throw ChatFailure("Couldn’t open Knowledge. Check your local MLX setup.")
            }
            if let message = result.error { throw ChatFailure(message) }
            return result
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    func add(_ files: [ChatAttachment], to id: String) async throws -> Reply {
        let sources = try files.map(Source.init)
        return try await run(Request(op: "add", collection: id, sources: sources))
    }

    func rank(_ file: ChatAttachment, question: String) async throws -> [DocumentPassage] {
        let response = try await run(Request(op: "rank", sources: [try Source(file)], query: question))
        return (response.hits ?? []).compactMap { hit in
            let passage = DocumentPassage(fileID: file.id, page: hit.page, bytes: hit.start..<(hit.start + hit.text.utf8.count))
            return passage.text(in: file) == hit.text ? passage : nil
        }
    }
}

extension Workspace {
    var selectedCollection: KnowledgeCollection? {
        guard !hasMedia, filesToSend.isEmpty else { return nil }
        if let collectionChoice { return collections.first { $0.id == collectionChoice } }
        guard let project = activeChat == nil ? draftProject : current?.project else { return nil }
        return collections.first { $0.project == project }
    }

    func refreshCollections() async {
        guard installed, !knowledgeBusy else { return }
        knowledgeBusy = true
        defer { knowledgeBusy = false }
        do { collections = try await knowledge.run(.init(op: "list")).collections ?? [] }
        catch { problem = error.localizedDescription }
    }

    func copyToTraining(_ file: KnowledgeCollection.File, collection: String) {
        guard !trainingLocked, !knowledgeBusy else { return }
        let setID = studio.current.id
        knowledgeBusy = true
        Task {
            defer { knowledgeBusy = false }
            do {
                let response = try await knowledge.run(.init(op: "read", collection: collection, file: file.id))
                guard let source = response.attachment, !trainingLocked, setID == studio.current.id else {
                    throw ChatFailure("The training set changed. Pick the file again.")
                }
                guard studio.material.files.count < 12, source.text.utf8.count <= 240_000 else {
                    throw ChatFailure("Use up to 12 files, with up to 240 KB of text in each.")
                }
                guard !studio.material.files.contains(where: { $0.text == source.text }) else {
                    throw ChatFailure("This file is already in this training set.")
                }
                studio.material.files.append(TrainingSource(name: source.name, text: source.text, pdf: source.pdf))
                studio.input = .examples
                studio.go(.add)
                page = .train
            } catch { problem = error.localizedDescription }
        }
    }
}

extension ChatPrompt {
    func withKnowledge(_ collection: KnowledgeCollection, worker: KnowledgeWorker, retriever: DocumentRetriever, budget: Int,
                       query: String, prior: String?, history: [Turn]) async throws -> ChatPrompt {
        let task = Self.task(for: query)
        var result = self
        result.topic = prior
        // A broad question about a single saved file uses the same page
        // selection and size limits as that file attached directly to Chat.
        if collection.files.count == 1, task != .question, prior == nil, let file = collection.files.first {
            let reply = try await worker.run(.init(op: "read", collection: collection.id, file: file.id))
            guard let attachment = reply.attachment else { throw ChatFailure("This file is no longer here.") }
            let context = try await retriever.retrieve(files: [attachment], query: query, task: task, budget: budget)
            let hits = context.passages.compactMap { passage -> KnowledgeHit? in
                guard let text = passage.text(in: attachment) else { return nil }
                return KnowledgeHit(fileID: file.id, name: file.name, page: passage.page,
                                    start: passage.bytes.lowerBound, text: text)
            }
            result.setEvidence(DocumentReply(fileIDs: [], task: task, method: context.method, collection: collection.id,
                                             collectionName: collection.name, matches: hits), history: history)
            return result
        }
        let lookup = DocumentCheck.lookup(query, prior: prior)
        let matches = try await worker.run(.init(op: "search", collection: collection.id, query: lookup))
        var remaining = budget
        var selected = [KnowledgeHit]()
        for hit in matches.hits ?? [] {
            let cost = hit.text.utf8.count + hit.name.utf8.count + 48
            if cost > remaining { continue }
            remaining -= cost
            selected.append(hit)
        }
        if selected.isEmpty && matches.hits?.isEmpty == false {
            throw ChatFailure("No passages fit. Shorten your question or lower the reply limit.")
        }
        result.setEvidence(DocumentReply(fileIDs: [], task: task, method: .ranked, collection: collection.id,
                                         collectionName: collection.name, matches: selected), history: history)
        return result
    }
}
