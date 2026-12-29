import Foundation

struct TrainingDraft: Equatable, Sendable {
    var question: String
    var answer: String
}

/// The model writes only the question. The answer is a passage from the
/// selected text, so an invented answer can never become a draft.
enum TrainingGenerator {
    enum Failure: LocalizedError {
        case source, goal, count, offline, rejected, noQuestions

        var errorDescription: String? {
            switch self {
            case .source: "Choose a shorter piece of readable text."
            case .goal: "Use a short note about what you want to teach."
            case .count: "Choose from one to five examples per section."
            case .offline: "Check that your model is running on this Mac and try again."
            case .rejected: "The model could not read this section. Try shorter notes or a different model."
            case .noQuestions: "The model could not make a clear question. Try a few short facts or write your own example."
            }
        }
    }

    private static let byteLimit = 2_400
    private static let trim = CharacterSet.whitespacesAndNewlines

    // Keep paragraphs and sentences together when possible. Split oversized
    // lines on whitespace or a character boundary. Never discard a text tail.
    static func chunks(_ text: String) -> [String] {
        var pieces: [String] = []
        var start = text.startIndex
        while start < text.endIndex {
            var cursor = start
            var size = 0
            var line: String.Index?
            var sentence: String.Index?
            var space: String.Index?
            while cursor < text.endIndex {
                let c = text[cursor]
                let next = text.index(after: cursor)
                let width = text[cursor..<next].utf8.count
                if size + width > byteLimit && cursor > start { break }
                size += width
                cursor = next
                if size < byteLimit / 2 { continue }
                if c.isNewline { line = cursor }
                if c.isWhitespace { space = cursor }
                if "。！？".contains(c) || (".!?".contains(c) && cursor < text.endIndex && text[cursor].isWhitespace) {
                    sentence = cursor
                }
            }
            let end = cursor == text.endIndex ? cursor : line ?? sentence ?? space ?? cursor
            let piece = text[start..<end].trimmingCharacters(in: trim)
            if !piece.isEmpty { pieces.append(piece) }
            start = end
        }
        return pieces
    }

    static func generate(excerpt: String, goal: String, count: Int, port: Int, model: String,
                         key: String) async throws -> [TrainingDraft] {
        try Task.checkCancellation()
        guard (1...5).contains(count) else { throw Failure.count }
        guard excerpt.utf8.count <= byteLimit, !excerpt.trimmingCharacters(in: trim).isEmpty,
              !excerpt.contains("\0") else { throw Failure.source }
        guard goal.utf8.count <= 1_024 else { throw Failure.goal }
        let goal = goal.trimmingCharacters(in: trim)
        let topics = candidates(in: excerpt, goal: goal, count: count)
        guard !topics.isEmpty else { throw Failure.noQuestions }
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        var drafts: [TrainingDraft] = []
        // A bad question should not ruin a useful section. Try at most two
        // spare sentences and never retry indefinitely on an unhelpful model.
        for answer in topics.prefix(count + 2) {
            try Task.checkCancellation()
            let request = try request(answer: answer, goal: goal, port: port, model: model, key: key)
            let raw = try await read(request, session: session)
            try Task.checkCancellation()
            guard let question = parseQuestion(raw, answer: answer),
                  !drafts.contains(where: { $0.question.caseInsensitiveCompare(question) == .orderedSame })
            else { continue }
            drafts.append(TrainingDraft(question: question, answer: answer))
            if drafts.count == count { break }
        }
        guard !drafts.isEmpty else { throw Failure.noQuestions }
        return drafts
    }

    // Keep the first row of a recognized table with every slice. Never send
    // half a row to the model as a standalone statement.
    static func documentChunks(_ page: String) -> [String] {
        var parts: [String] = [], prose: [String] = [], table: [String] = []
        func flushText() {
            if prose.isEmpty { return }
            parts += chunks(prose.joined(separator: "\n"))
            prose = []
        }
        func flushTable() {
            guard let heading = table.first else { return }
            var part = heading
            for line in table.dropFirst() {
                if part.utf8.count + 1 + line.utf8.count > byteLimit && part != heading {
                    parts.append(part)
                    part = heading
                }
                part += "\n" + line
            }
            parts.append(part)
            table = []
        }
        for line in page.components(separatedBy: "\n") {
            if line.hasPrefix("| ") && line.hasSuffix(" |") {
                flushText()
                table.append(line)
            } else {
                flushTable()
                prose.append(line)
            }
        }
        flushText()
        flushTable()
        return parts
    }

    static func statements(in excerpt: String) -> [String] {
        var facts: [String] = []
        if excerpt.hasPrefix("| "), excerpt.hasSuffix(" |") {
            let rows = excerpt.components(separatedBy: "\n")
            guard let heading = rows.first, !heading.contains("|  |") else { return [] }
            for row in rows.dropFirst() where !row.contains("|  |") {
                facts.append(heading + "\n" + row)
            }
            return facts
        }
        for row in excerpt.split(whereSeparator: \.isNewline) {
            let text = String(row)
            text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
                guard let fact = sentence?.trimmingCharacters(in: trim), fact.count >= 4,
                      fact.rangeOfCharacter(from: .letters) != nil, !fact.hasSuffix("?"), !fact.hasSuffix("？"),
                      !facts.contains(fact) else { return }
                facts.append(fact)
            }
        }
        return facts
    }

    // Prefer source sentences matching a requested topic, then sample across
    // the section. This keeps long notes from only teaching the opening lines.
    static func candidates(in excerpt: String, goal: String, count: Int) -> [String] {
        let facts = statements(in: excerpt).filter { TextQuality.issue($0) == nil }
        guard count > 0, facts.count > count else { return facts }
        func terms(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }
                .filter { $0.count >= 3 }.map(String.init))
        }
        let focus = terms(goal)
        let indices = (0..<count).map { $0 * (facts.count - 1) / max(1, count - 1) }
        let order = indices + facts.indices.filter { !indices.contains($0) }
        let scores = facts.map { fact -> Int in
            // Prefer complete statements to headings or isolated page labels.
            let overlap = focus.intersection(terms(fact)).count
            return 2 * overlap + (fact.count >= 15 ? 1 : 0)
        }
        return order.sorted { scores[$0] > scores[$1] }.map { facts[$0] }
    }

    static func parseQuestion(_ text: String, answer: String) -> String? {
        guard text.utf8.count <= 8_192, TextQuality.issue(answer) == nil, !TextQuality.loops(text) else { return nil }
        var body = text
        // Several chat templates insert the opening thought marker themselves.
        for token in ["</think>", "</thinking>", "</analysis>"] {
            if let end = body.range(of: token, options: [.backwards, .caseInsensitive]) {
                body = String(body[end.upperBound...])
            }
        }
        guard !body.contains("<"), !body.contains(">") else { return nil }
        let lines = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: trim) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") }
        guard lines.count == 1 else { return nil }
        let decoration = CharacterSet(charactersIn: "*_\"“”`").union(trim)
        let question = lines[0].trimmingCharacters(in: decoration)
            .replacingOccurrences(of: #"(?i)^(?:[-*]\s+|\d+[.)]\s+)?(?:(?:question|q)\s*:\s*)?"#,
                                  with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: decoration)
        guard (4...360).contains(question.count),
              let last = question.last, "?？؟".contains(last),
              !question.dropLast().contains(where: { "?？؟".contains($0) }),
              question.rangeOfCharacter(from: .letters) != nil,
              question.rangeOfCharacter(from: .controlCharacters) == nil,
              question.range(of: #"(?i)^(?:sorry\b|error\b|i (?:can[’']t|cannot)\b|\[|\{)"#, options: .regularExpression) == nil,
              question.caseInsensitiveCompare(answer) != .orderedSame else { return nil }
        // A question can also invent facts. Reject numbers absent from its answer.
        let numbers = Set(answer.split(whereSeparator: { !$0.isNumber }))
        guard question.split(whereSeparator: { !$0.isNumber }).allSatisfy(numbers.contains) else { return nil }
        return question
    }

    // Fixed loopback + ephemeral state + no redirects. Never use an address
    // from the document, the shared network URL or the Chat transcript.
    private final class LoopbackOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 180
        return URLSession(configuration: config, delegate: LoopbackOnly(), delegateQueue: nil)
    }

    static func request(answer: String, goal: String, port: Int, model: String, key: String) throws -> URLRequest {
        guard (1024...65535).contains(port), !model.isEmpty, !key.isEmpty,
              key.rangeOfCharacter(from: .newlines) == nil,
              let url = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions") else { throw Failure.offline }
        let focus = goal.isEmpty ? "" : "Focus on \(goal)."
        let prompt = """
        Write a single question for this exact answer. Use the same words as the answer. Reply with only the question. \(focus)

        \(answer)
        """
        var request = URLRequest(url: url, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "stream": true, "max_tokens": 192,
            "messages": [["role": "user", "content": prompt]]
        ])
        return request
    }

    private static func read(_ request: URLRequest, session: URLSession) async throws -> String {
        do {
            return try await withTaskCancellationHandler {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.url == request.url else { throw Failure.offline }
                guard http.statusCode == 200, http.mimeType == "text/event-stream" else {
                    throw http.statusCode == 400 ? Failure.rejected : Failure.offline
                }
                var stream = ChatStream()
                var output = ""
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    guard line.utf8.count <= 16_384 else { throw Failure.rejected }
                    if let fragment = try stream.read(line) { output += fragment }
                    guard stream.activity == nil, stream.proposal == nil, stream.toolResult == nil,
                          output.utf8.count <= 8_192 else { throw Failure.rejected }
                    if stream.done { break }
                }
                guard try stream.completed() == .stop else { return "" }
                return output
            } onCancel: {
                session.invalidateAndCancel()
            }
        } catch {
            try Task.checkCancellation()
            if let failure = error as? Failure { throw failure }
            if error is ChatStream.StreamError { throw Failure.rejected }
            throw Failure.offline
        }
    }
}
