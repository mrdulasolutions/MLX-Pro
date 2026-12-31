import AppKit
import UniformTypeIdentifiers

extension Workspace {
    var current: ChatSummary? { history.first { $0.id == activeChat } }
    var chatBusy: Bool { streaming || pendingChat || importing }
    var missingChatAddOn: Bool {
        guard let id = current?.adapter, !id.isEmpty else { return false }
        return !savedAddOns.contains { $0.id == id }
    }
    var viewOnly: Bool {
        guard let current else { return false }
        return current.model != selected || current.adapter != adapter || missingChatAddOn || model == nil
    }
    var mediaModel: Bool { model?.inputs.vision == true || model?.inputs.sound == true }
    var usesMedia: Bool { mediaModel && adapter.isEmpty && !online }
    var needsMediaSetup: Bool { usesMedia && !mediaInstalled }
    var hasMedia: Bool { promptTurns.contains { $0.files.contains { $0.kind != .document } } }
    var canChooseFiles: Bool {
        !hasMedia && filesToSend.isEmpty && turns.contains { $0.files.contains { $0.kind == .document } }
    }

    // With saved files off, keep subsequent conversation but omit earlier
    // file turns and their answers, even on a retry or tool request.
    var chatInputTurns: [Turn] {
        // Collection evidence belongs to one scoped answer. Never replay
        // it into another collection, an MCP request, or ordinary chat.
        var history = [Turn]()
        for turn in promptTurns {
            if turn.documentReply?.collection != nil {
                if history.last?.role == "user" { history.removeLast() }
            } else { history.append(turn) }
        }
        guard !useSavedFiles, let last = history.lastIndex(where: {
            $0.documentReply != nil || $0.files.contains { $0.kind == .document }
        }) else { return history }
        return Array(history.dropFirst(last + (history[last].role == "user" ? 2 : 1)))
    }
    var needsPDFReview: Bool { filesToSend.contains { $0.pdf?.needsReview == true } }
    var canSend: Bool {
        !chatBusy && !viewOnly && !studio.drafting && (online || canLoad) && chatInstalled && !needsMediaSetup && !needsPDFReview
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func reviewPDF(_ id: UUID, text: String) throws {
        guard !chatBusy, let i = filesToSend.firstIndex(where: { $0.id == id }), let report = filesToSend[i].pdf else {
            throw ChatFailure("This file is no longer in your draft.")
        }
        var files = filesToSend
        files[i].pdf = try report.checked(text, limit: documentBudget)
        files[i].text = text
        try validateFiles(files)
        filesToSend = files
    }

    func refreshHistory() throws {
        guard let archive else { return }
        (projects, history) = try archive.list()
    }

    @discardableResult func updateHistory(_ action: (ChatArchive) throws -> Void) -> Bool {
        do {
            guard let archive else { throw ChatFailure("Local history is unavailable.") }
            try action(archive)
            try refreshHistory()
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    func saveConversation() {
        guard !turns.isEmpty, let model, !viewOnly, archive != nil else { return }
        let title = String((turns.first?.text ?? "Chat").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(70))
        var chat = current ?? ChatSummary(id: draftID, title: title, project: draftProject, model: selected,
                                          modelName: model.title, adapter: adapter, updated: Date())
        chat.updated = Date()
        saveFailed = !updateHistory { try $0.save(chat, turns: turns) }
        if !saveFailed { activeChat = chat.id }
    }

    func newChatForModel() {
        guard !keepingConversation else { return }
        let source = collectionChoice
        newChat(in: activeChat == nil ? draftProject : current?.project)
        collectionChoice = source
    }

    /// Only an explicit choice in Chat continues the same conversation.
    /// Training, opening an archive and selecting a server keep their own behavior.
    func switchChatModel(to id: String) {
        guard idle, !chatBusy, !viewOnly, !saveFailed, selected != id,
              let next = models.first(where: { $0.id == id }) else { return }
        for file in promptTurns.flatMap(\.files) + filesToSend where file.kind != .document {
            let supported = file.kind == .audio ? next.inputs.sound : next.inputs.vision
            guard supported else {
                problem = "\(next.title) can’t read the media in this chat. Choose another model or start a new chat."
                return
            }
        }
        var transcript = turns
        if let chat = current {
            for i in transcript.indices where transcript[i].role == "assistant" && transcript[i].replyModel == nil {
                transcript[i].replyModel = chat.modelName
            }
            let updated = ChatSummary(id: chat.id, title: chat.title, project: chat.project,
                                      model: id, modelName: next.title, adapter: "", updated: .now)
            guard updateHistory({ try $0.save(updated, turns: transcript) }) else { return }
        }
        keepingConversation = true
        defer { keepingConversation = false }
        selected = id
        turns = transcript
        loadedWindow = nil
        lastPromptTokens = nil
        rate = 0
        chosenConnections.removeAll()
        declinedTool = nil
        problem = nil
    }

    func newChat(in project: UUID? = nil) {
        guard !streaming && !pendingChat else { return }
        activeChat = nil
        lastPromptTokens = nil
        draftProject = project
        draftID = UUID()
        retriever = DocumentRetriever(worker: knowledge)
        collectionChoice = nil
        useSavedFiles = true
        chosenConnections.removeAll()
        declinedTool = nil
        proposal = nil
        turns = []
        filesToSend = []
        prompt = ""
        saveFailed = false
        rate = 0
    }

    func openChat(_ chat: ChatSummary) {
        guard !chatBusy else { return }
        do {
            guard let content = try archive?.read(chat.id) else { return }
            if idle, models.contains(where: { $0.id == chat.model }) {
                selected = chat.model
                if chat.adapter.isEmpty || matchingAdapters.contains(where: { $0.path == chat.adapter }) {
                    adapter = chat.adapter
                }
            }
            newChat(in: chat.project)
            activeChat = chat.id
            collectionChoice = content.last(where: { $0.role == "user" })?.knowledgeChoice
            turns = content.map { stored in
                var turn = stored
                if turn.role == "assistant" && turn.stoppedLoop == nil { turn.stoppedLoop = turn.repeating }
                return turn
            }
            if !chat.adapter.isEmpty, !missingChatAddOn, turns.contains(where: \.repeating) {
                studio.failedRuns.insert(chat.adapter)
            }
            page = .chat
        } catch { problem = error.localizedDescription }
    }

    func addProject(_ name: String, editing project: ChatProject? = nil) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        guard !projects.contains(where: { $0.id != project?.id && $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame }) else {
            problem = "Choose a different project name."
            return
        }
        let id = project?.id ?? UUID()
        if updateHistory({ try $0.project(id, name: String(title.prefix(80))) }), project == nil, turns.isEmpty {
            draftProject = id
        }
    }

    func removeProject(_ project: ChatProject) {
        guard updateHistory({ try $0.removeProject(project.id) }) else { return }
        if draftProject == project.id { draftProject = nil }
        if let group = collections.first(where: { $0.project == project.id }) {
            Task {
                do {
                    _ = try await knowledge.run(.init(op: "link", collection: group.id))
                    await refreshCollections()
                } catch { problem = error.localizedDescription }
            }
        }
    }

    func removeChat(_ chat: ChatSummary) {
        guard !chatBusy else { return }
        if updateHistory({ try $0.delete(chat.id) }), activeChat == chat.id { newChat(in: chat.project) }
    }

    func restriction(_ kind: FileKind) -> String? {
        guard let model else { return "Choose a model first." }
        if viewOnly { return "Reopen this chat with its original model and add-on." }
        if !installed { return "Set up MLX first." }
        if kind == .document { return nil }
        if kind == .audio ? !model.inputs.sound : !model.inputs.vision {
            return "\(model.title) has no supported \(kind == .audio ? "audio" : "vision") processor."
        }
        if !adapter.isEmpty { return "Choose Original model to use media." }
        if online { return "Stop the text server before using media." }
        if !mediaInstalled { return "Set up local media support first." }
        return nil
    }

    func validateFiles(_ files: [ChatAttachment]) throws {
        guard files.count <= 6 else { throw ChatFailure("Attach up to six files per message.") }
        let all = promptTurns.flatMap(\.files) + files
        for file in all {
            if let problem = restriction(file.kind) { throw ChatFailure(problem) }
        }
        guard all.filter({ $0.kind == .audio }).count <= 1 else {
            throw ChatFailure("Only one audio clip fits in a conversation. Start a new chat for another.")
        }
        guard all.filter({ $0.kind != .audio }).reduce(0, { $0 + $1.data.count }) <= 8 else {
            throw ChatFailure("This chat supports eight images or video frames in total. Each video uses four frames.")
        }
        let bytes = usesMedia && all.contains(where: { $0.kind != .document }) ? 24_000 : documentBudget
        guard all.reduce(0, { $0 + $1.readableText.utf8.count }) <= bytes else {
            throw ChatFailure("This chat can hold up to \(bytes / 1000) KB of document text. Use a shorter excerpt or start a new chat.")
        }
    }

    func pickFiles(_ kind: FileKind? = nil) {
        guard !chatBusy else { return }
        let panel = NSOpenPanel()
        panel.title = "Attach to Chat"
        panel.prompt = "Attach"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        let types = (kind.map { [$0] } ?? FileKind.allCases).filter { restriction($0) == nil }.flatMap(\.types)
        guard !types.isEmpty else { return }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK else { return }
        attach(panel.urls)
    }

    func attach(_ urls: [URL]) {
        guard !chatBusy, !urls.isEmpty else { return }
        do {
            guard urls.count + filesToSend.count <= 6 else { throw ChatFailure("Attach up to six files per message.") }
            for url in urls {
                guard url.isFileURL else { throw ChatFailure("Only local files can be attached.") }
                if let message = restriction(try FileKind.identify(url)) { throw ChatFailure(message) }
            }
        } catch { problem = error.localizedDescription; return }
        importing = true
        let owner = draftID, runtime = Self.runtime, python = Self.python
        fileImportTask = Task {
            defer { importing = false; importProgress = ""; fileImportTask = nil }
            do {
                var prepared: [ChatAttachment] = []
                for url in urls {
                    try Task.checkCancellation()
                    importProgress = "Reading \(url.lastPathComponent)…"
                    let file = try await ChatAttachment.prepare(url, runtime: runtime, python: python, textByteLimit: documentBudget) { page, pages in
                        self.importProgress = "Reading \(url.lastPathComponent) · Page \(page) of \(pages)"
                    }
                    prepared.append(file)
                }
                try Task.checkCancellation()
                guard owner == draftID else { return }
                try validateFiles(filesToSend + prepared)
                filesToSend += prepared
            } catch is CancellationError { return }
            catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}
