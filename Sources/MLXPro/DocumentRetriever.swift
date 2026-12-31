import Foundation
import NaturalLanguage
import VecturaKit
import VecturaNLKit

/// An exact range in the saved attachment. No second copy in chat history,
/// model-generated links or access to files outside this conversation.
struct DocumentPassage: Codable, Hashable, Sendable {
    let fileID: UUID
    let page: Int?
    var bytes: Range<Int>

    func text(in file: ChatAttachment) -> String? {
        let data = file.text.utf8
        guard file.id == fileID, bytes.lowerBound >= 0, bytes.upperBound <= data.count else { return nil }
        let start = data.index(data.startIndex, offsetBy: bytes.lowerBound)
        let end = data.index(start, offsetBy: bytes.count)
        return String(bytes: data[start..<end], encoding: .utf8)
    }

    func label(in file: ChatAttachment) -> String {
        file.name.split(whereSeparator: \.isNewline).joined(separator: " ") + (page.map { " · Page \($0)" } ?? "")
    }

    static func pages(_ file: ChatAttachment) -> [Self] {
        let parts = file.pdf == nil ? [file.text] : file.text.components(separatedBy: "\u{c}")
        var offset = 0
        return parts.enumerated().compactMap { i, part in
            let end = offset + part.utf8.count
            defer { offset = end + 1 }
            guard !part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Self(fileID: file.id, page: file.pdf == nil ? nil : i + 1, bytes: offset..<end)
        }
    }

    /// Keep sentence/line boundaries and some neighboring text at a cut.
    /// Long unbroken strings are split at a Unicode boundary.
    func chunks(in file: ChatAttachment) -> [Self] {
        guard bytes.count > 900, let text = text(in: file) else { return [self] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        let data = text.utf8
        let ends = tokenizer.tokens(for: text.startIndex..<text.endIndex).map(\.upperBound)
        var chunks = [Self]()
        var start = text.startIndex
        var boundary = 0
        while start < text.endIndex {
            var end = data.index(start, offsetBy: 900, limitedBy: data.endIndex) ?? data.endIndex
            if end < data.endIndex {
                while end.samePosition(in: text.unicodeScalars) == nil { end = data.index(before: end) }
                while boundary < ends.count && ends[boundary] <= end { boundary += 1 }
                if boundary > 0, data.distance(from: start, to: ends[boundary - 1]) >= 450 {
                    end = ends[boundary - 1]
                } else if let space = data[data.index(end, offsetBy: -200)..<end].lastIndex(where: { $0 == 32 || $0 == 10 }) {
                    end = data.index(after: space)
                }
            }
            let lo = bytes.lowerBound + data.distance(from: data.startIndex, to: start)
            let hi = lo + data.distance(from: start, to: end)
            chunks.append(Self(fileID: fileID, page: page, bytes: lo..<hi))
            if end == data.endIndex { break }
            start = data.index(end, offsetBy: -140)
            while start.samePosition(in: text.unicodeScalars) == nil { start = data.index(after: start) }
            if let space = data[start..<end].firstIndex(where: { $0 == 32 || $0 == 10 }) {
                start = data.index(after: space)
            }
        }
        return chunks
    }
}

/// Read-only storage for VecturaKit. Its BM25 index and the document vectors
/// live only for this selection in this window.
private struct PassageStore: VecturaStorage {
    let documents: [VecturaDocument]
    func loadDocuments() async throws -> [VecturaDocument] { documents }
    func createStorageDirectoryIfNeeded() async throws {}
    func saveDocument(_ document: VecturaDocument) async throws { throw CocoaError(.fileWriteNoPermission) }
    func deleteDocument(withID id: UUID) async throws { throw CocoaError(.fileWriteNoPermission) }
    func updateDocument(_ document: VecturaDocument) async throws { throw CocoaError(.fileWriteNoPermission) }
}

struct DocumentContext: Sendable {
    enum Method: String, Codable { case full, hybrid, keyword, overview, ranked }
    let method: Method
    let passages: [DocumentPassage]
}

actor DocumentRetriever {
    private struct Index {
        let files: [ChatAttachment]
        let ranges: [UUID: DocumentPassage]
        let store: PassageStore
        let lexical: BM25SearchEngine
        let hybrid: HybridSearchEngine?
    }
    private var index: Index?
    private let semantic: Bool
    private let worker: KnowledgeWorker?
    init(semantic: Bool = true, worker: KnowledgeWorker? = nil) {
        self.semantic = semantic
        self.worker = worker
    }

    private func build(_ files: [ChatAttachment], chunks: [DocumentPassage]) async throws -> Index {
        let embedder = semantic ? try? await NLContextualEmbedder() : nil
        var ranges = [UUID: DocumentPassage]()
        var documents = [VecturaDocument]()
        var vectorSize = 0
        for chunk in chunks {
            try Task.checkCancellation()
            guard let file = files.first(where: { $0.id == chunk.fileID }),
                  let text = chunk.text(in: file), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let raw = try? await embedder?.embed(text: text)
            let vector = raw.flatMap { try? VectorMath.normalizeEmbedding($0) } ?? []
            if !vector.isEmpty { vectorSize = vector.count }
            let record = VecturaDocument(text: text, embedding: vector)
            ranges[record.id] = chunk
            documents.append(record)
        }
        let lexical = BM25SearchEngine()
        // VecturaKit expects a rectangular matrix. Keep a lexical-only
        // record searchable even if Apple cannot embed one passage.
        if vectorSize > 0 {
            for i in documents.indices where documents[i].embedding.isEmpty {
                let doc = documents[i]
                documents[i] = VecturaDocument(id: doc.id, text: doc.text, embedding: [Float](repeating: 0, count: vectorSize))
            }
        }
        let hybrid = vectorSize > 0 ? embedder.map {
            HybridSearchEngine(vectorEngine: VectorSearchEngine(embedder: $0, strategy: .fullMemory),
                               textEngine: lexical)
        } : nil
        return Index(files: files, ranges: ranges, store: PassageStore(documents: documents),
                     lexical: lexical, hybrid: hybrid)
    }

    func retrieve(files: [ChatAttachment], query: String, task: DocumentReply.Task, budget: Int) async throws -> DocumentContext {
        try Task.checkCancellation()
        guard !files.isEmpty, files.allSatisfy({ $0.kind == .document && $0.pdf?.needsReview != true }) else {
            throw ChatFailure("Check the text in your files first.")
        }
        if let index, !index.files.elementsEqual(files, by: {
            $0.id == $1.id && ($0.pdf == nil) == ($1.pdf == nil) && $0.text.utf8.elementsEqual($1.text.utf8)
        }) { self.index = nil }

        let pages = files.flatMap(DocumentPassage.pages)
        let fullCost = files.reduce(0) { $0 + $1.text.utf8.count + $1.name.utf8.count + 40 } + pages.count * 32
        if fullCost <= min(budget, task == .question ? 4_800 : 14_000) {
            return DocumentContext(method: .full, passages: pages)
        }
        func split(_ file: ChatAttachment) throws -> [DocumentPassage] {
            try pages.filter { $0.fileID == file.id }.flatMap { page in
                try Task.checkCancellation()
                return page.chunks(in: file)
            }
        }
        let candidates: [DocumentPassage]
        var method = DocumentContext.Method.overview
        if task != .question {
            // A broad overview needs coverage across the document. Sample
            // at regular intervals when even the overview will not fit.
            let share = max(1, budget / files.count / 1050)
            candidates = try files.flatMap { file -> [DocumentPassage] in
                let chunks = try split(file)
                let count = min(chunks.count, share)
                return (0..<count).map { chunks[$0 * (chunks.count - 1) / max(1, count - 1)] }
            }
        } else if let worker, worker.ready, files.count == 1, query.utf8.count <= 4096 {
            candidates = try await worker.rank(files[0], question: query)
            method = .ranked
        } else {
            let snapshot: Index
            if let index { snapshot = index }
            else {
                snapshot = try await build(files, chunks: files.flatMap(split))
                try Task.checkCancellation()
                index = snapshot
            }
            let limit = files.count == 1 ? 8 : max(8, snapshot.store.documents.count)
            let options = try SearchOptions(numResults: limit)
            let request = SearchQuery.text(query)
            let hits: [VecturaSearchResult]
            if let hybrid = snapshot.hybrid, let results = try? await hybrid.search(
                query: request, storage: snapshot.store, options: options
            ), !results.isEmpty {
                hits = results
                method = .hybrid
            } else {
                hits = try await snapshot.lexical.search(query: request, storage: snapshot.store, options: options)
                method = .keyword
            }
            // Give each selected file a chance to contribute to a comparison
            // before taking a second passage from the highest ranked file.
            let ranked = hits.compactMap { snapshot.ranges[$0.id] }
            var seen = Set<UUID>()
            let first = ranked.filter { seen.insert($0.fileID).inserted }
            let skip = Set(first)
            candidates = first + ranked.filter { !skip.contains($0) }
        }
        try Task.checkCancellation()
        var chosen = [DocumentPassage]()
        var remaining = task == .question ? min(budget, max(4_800, files.count * 1_200)) : budget
        for candidate in candidates {
            guard let file = files.first(where: { $0.id == candidate.fileID }) else { continue }
            let cost = candidate.bytes.count + file.name.utf8.count + 40
            guard cost <= remaining else { continue }
            remaining -= cost
            var merged = candidate
            var position = chosen.count
            for i in chosen.indices.reversed() where chosen[i].fileID == file.id && chosen[i].page == candidate.page &&
                chosen[i].bytes.overlaps(merged.bytes) {
                let other = chosen.remove(at: i).bytes
                merged.bytes = min(other.lowerBound, merged.bytes.lowerBound)..<max(other.upperBound, merged.bytes.upperBound)
                position = i
            }
            chosen.insert(merged, at: position)
            if task == .question && chosen.count >= max(8, files.count) { break }
        }
        if chosen.isEmpty && !candidates.isEmpty {
            throw ChatFailure("There’s too little room for the file text. Lower the reply limit or shorten your question.")
        }
        return DocumentContext(method: method, passages: chosen)
    }
}
