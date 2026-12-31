import Foundation

/// A reference points to attachments in this transcript only. No paths or
/// separate document store. Old transcripts decode without this metadata.
struct DocumentReply: Codable {
    enum Task: String, Codable { case overview, details, question }
    let fileIDs: [UUID]
    let task: Task
    var original: String?
    var warning: String?
    var fromSearch: Bool? // Legacy transcripts that quoted a row directly.
    var method: DocumentContext.Method?
    var passages: [DocumentPassage]?
    var collection: String?
    var collectionName: String?
    var matches: [KnowledgeHit]?

    func evidence(in files: [ChatAttachment]) -> [(label: String, text: String)] {
        if let matches { return matches.map { ($0.label, $0.text) } }
        return (passages ?? []).compactMap { passage in
            guard let file = files.first(where: { $0.id == passage.fileID }),
                  let text = passage.text(in: file) else { return nil }
            return (passage.label(in: file), text)
        }
    }
    var isExcerpt: Bool { fromSearch == true || original != nil }

    /// Help the reader spot a value copied from a different field. Only
    /// show a unique literal match, never infer what a number represents.
    func matchingLine(for answer: String, in files: [ChatAttachment]) -> String? {
        guard task == .question, !isExcerpt, answer.utf8.count <= 200 else { return nil }
        let values = Set(Self.numbers(in: answer))
        guard !values.isEmpty else { return nil }
        var found: String?
        for item in evidence(in: files) {
            for row in item.text.split(whereSeparator: \.isNewline) where row.count <= 180 {
                let line = String(row).trimmingCharacters(in: .whitespaces)
                guard values.isSubset(of: Self.numbers(in: line)), line.contains(where: \.isLetter) else { continue }
                guard found == nil else { return nil }
                found = line
            }
        }
        return found
    }

    private static let number = try! NSRegularExpression(pattern: #"[-−]?\d+(?:[.,]\d+)*%?"#)
    private static func numbers(in text: String) -> [String] {
        let ns = text as NSString
        return number.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    func files(in turns: [Turn]) -> [ChatAttachment] {
        var ids = Set(fileIDs)
        return turns.filter { $0.role == "user" }.flatMap(\.files).filter { ids.remove($0.id) != nil }
    }

    // Conservative checks for obvious failures. A matching amount alone does
    // not establish that a model chose the correct row, year or label.
    private static let currency = try! NSRegularExpression(pattern: #"\(\s*[$£€]\s*[0-9]+(?:[.,][0-9]+)*\s*\)|(?:[-−]\s*)?[$£€]\s*[-−]?[0-9]+(?:[.,][0-9]+)*"#)
    static func amounts(_ text: String) -> Set<String> {
        let ns = text as NSString
        return Set(currency.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range).filter { !$0.isWhitespace }
        })
    }

    /// Keep the source wording and row order. A clipped opening paragraph
    /// can leave every amount and its label outside the visible excerpt.
    static func excerpt(_ text: String) -> String {
        if text.count <= 1400 { return text }
        let rows = text.components(separatedBy: .newlines)
        var indices = Set<Int>()
        for i in rows.indices where !amounts(rows[i]).isEmpty {
            if i > 0 { indices.insert(i - 1) }
            indices.insert(i)
        }
        let candidates = indices.isEmpty ? Array(rows.indices) : indices.union(rows.indices.prefix(3)).sorted()
        var result = "", last = -1
        for i in candidates {
            let separator = last < 0 ? "" : i == last + 1 ? "\n" : "\n…\n"
            guard result.count + separator.count + rows[i].count <= 2200 else { continue }
            result += separator + rows[i]
            last = i
        }
        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "Open the source below to read the full text." }
        return result + (last < rows.count - 1 ? "\n…" : "")
    }

    /// A bare figure can match the wrong field. Show the actual labeled rows
    /// in source order without inferring which field the user meant.
    static func amountChoices(_ answer: String, evidence: [(label: String, text: String)]) -> String? {
        guard answer.utf8.count <= 100, !answer.contains(where: \.isLetter),
              numbers(in: answer).count == 1, let value = numbers(in: answer).first else { return nil }
        var seen = Set<String>(), values = Set<String>(), lines = [String]()
        for item in evidence {
            var rows = [String]()
            for line in item.text.split(whereSeparator: \.isNewline) {
                let text = String(line)
                guard text.count <= 280, text.contains(where: \.isLetter),
                      seen.insert(item.label + "\n" + text).inserted else { continue }
                let currencies = amounts(text)
                guard !currencies.isEmpty else { continue }
                values.formUnion(currencies.flatMap { numbers(in: $0) })
                rows.append(text)
            }
            if !rows.isEmpty { lines.append(item.label + "\n" + rows.joined(separator: "\n")) }
        }
        guard values.count > 1, values.contains(value) else { return nil }
        return lines.joined(separator: "\n\n")
    }

    static func repeated(_ answer: String, previous: String, checkIntro: Bool = false) -> Bool {
        guard !previous.isEmpty else { return false }
        let words = ChatPrompt.normalized(answer).split(separator: " ")
        guard words.count >= 5 else { return false }
        let last = ChatPrompt.normalized(previous).split(separator: " ")
        if words == last { return true }
        // A copied introduction can bury a new fact deep in the reply.
        if checkIntro && words.count >= 24 && words.prefix(12).elementsEqual(last.prefix(12)) { return true }
        // Small formatting changes and a new preamble can mask a copied paragraph.
        // A newly supplied value is a meaningful difference.
        guard words.count >= 24, last.count >= 24,
              words.filter({ $0.contains(where: \.isNumber) }) == last.filter({ $0.contains(where: \.isNumber) }) else { return false }
        func phrases(_ parts: [Substring]) -> Set<String> {
            Set((0...(parts.count - 4)).map { parts[$0..<($0 + 4)].joined(separator: " ") })
        }
        let a = phrases(words), b = phrases(last)
        return a.intersection(b).count * 10 >= max(a.count, b.count) * 9
    }

    func issue(answer: String, previous: String, source: String) -> String? {
        if answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "The model didn’t give an answer."
        }
        if Self.repeated(answer, previous: previous, checkIntro: task == .question) {
            return "The model repeated its last answer."
        }
        let amounts = Self.amounts(source), given = Self.amounts(answer)
        if task == .question, answer.utf8.count <= 280 {
            let digits = Self.numbers(in: source).map { $0.filter(\.isNumber) }
            let unmatched = Self.numbers(in: answer).map { $0.filter(\.isNumber) }
                .contains { $0.count >= 3 && !digits.contains($0) }
            if unmatched { return "I couldn’t match a number in the reply to the file." }
        }
        if !given.isSubset(of: amounts) {
            return "The model gave an amount I couldn’t match to the file."
        }
        if task == .details && ((!amounts.isEmpty && given.isEmpty) ||
            (source.contains(where: \.isNumber) && !answer.contains(where: \.isNumber))) {
            return "The model left out numbers shown in the file."
        }
        return nil
    }
}

extension Workspace {
    func checkDocumentReply() {
        guard turns.count >= 2, let last = turns.last, last.role == "assistant",
              !last.repeating || adapter.isEmpty,
              var document = last.documentReply, !document.isExcerpt else { return }
        let question = turns[turns.count - 2].text
        let sources = document.files(in: turns)
        let context = ChatContinuity.compact(Array(promptTurns.dropLast(2)))
        let previous = context.count >= 2 && context[context.count - 2].text != question &&
            !ChatContinuity.canCopy(question) ? context.last?.text ?? "" : ""
        let evidence = document.evidence(in: sources)
        guard !evidence.isEmpty else { return }
        let choices = DocumentReply.amountChoices(last.text, evidence: evidence)
        let issue = last.repeating ? "The model started repeating. Here is the text from your file." :
            document.issue(answer: last.text, previous: previous, source: evidence.map(\.text).joined(separator: "\n"))
        guard choices != nil || issue != nil else { return }
        var revised = last
        document.original = last.text
        document.warning = choices == nil ? issue : "The model gave one number. Check the labels to see which amount you need."
        revised.documentReply = document
        let missing = document.task == .question && !last.repeating ? "I couldn’t verify that answer. Open the source below to check." : nil
        revised.text = choices ?? missing ?? evidence.prefix(3).map { item in
            item.label + "\n" + DocumentReply.excerpt(item.text)
        }.joined(separator: "\n\n")
        revised.stoppedLoop = false
        revised.hitReplyLimit = false
        turns[turns.count - 1] = revised
    }
}

/// Build an inference-only copy. In History the question stays verbatim,
/// the attachment remains on its original turn, and each answer is preserved.
struct ChatPrompt {
    var turns: [Turn]
    var document: DocumentReply?
    var topic: String?

    // Resolve one reference inside the current collection or exact file set.
    // Never treat generated prose as part of the search query.
    static func priorTopic(in turns: [Turn], collection: String? = nil, files: [UUID] = [], question: String) -> String? {
        guard task(for: question) != .overview else { return nil }
        if DocumentCheck.challenges(question) || DocumentCheck.asksAgain(question) {
            return DocumentCheck.subject(turns, files: files, collection: collection)
        }
        let words = Set(normalized(question).split(separator: " "))
        if followUp(question), !words.isDisjoint(with: ["here", "document", "doc", "file", "pdf", "other", "else", "all"]) {
            return nil
        }
        guard words.count <= 12, followUp(question) ||
            !words.isDisjoint(with: ["it", "its", "that", "they", "them", "those", "there", "this", "their"]) else { return nil }
        guard let prior = DocumentCheck.subject(turns, files: files, collection: collection),
              task(for: prior) == .question, (prior + "\n" + question).utf8.count <= 4096 else { return nil }
        return prior
    }
    var sources = [String]()

    /// The model receives only the selected evidence and the current scope's
    /// recent questions. Earlier documents and generated summaries stay out.
    mutating func setEvidence(_ doc: DocumentReply, history: [Turn]) {
        document = doc
        let evidence = doc.evidence(in: doc.files(in: history))
        sources = evidence.enumerated().map { index, row in
            let name = row.label.split(whereSeparator: \.isNewline).joined(separator: " ")
            return "[\(index + 1)] \(name)\n\(row.text)"
        }
        guard let current = turns.last else { return }
        if doc.task != .question {
            referenceQuestion = doc.task == .details ? topic : nil
            turns = [current]
            return
        }
        if DocumentCheck.asksAgain(current.text), let topic {
            // Retry the original request with fresh evidence and no previous
            // model prose. The saved transcript still contains the exact turn.
            turns = [Turn(role: "user", text: topic)]
            return
        }
        var prior = history[...]
        if prior.last?.role == "user" { prior = prior.dropLast() }
        var memory = [Turn]()
        let allowed = Set((doc.matches ?? []).map(\.fileID))
        while prior.count >= 2 && memory.count < 254 {
            let question = prior[prior.endIndex - 2], reply = prior[prior.endIndex - 1]
            guard question.role == "user", reply.role == "assistant", let previous = reply.documentReply,
                  previous.collection == doc.collection, Set(previous.fileIDs) == Set(doc.fileIDs) else { break }
            if Self.needsClarification(question.text) {
                prior = prior.dropLast(2)
                continue
            }
            guard previous.task == .question, !previous.isExcerpt, !reply.repeating, !reply.hitReplyLimit,
                  Self.task(for: question.text) == .question,
                  Set((previous.matches ?? []).map(\.fileID)).isSubset(of: allowed) else { break }
            if memory.isEmpty, let topic, question.text.hasPrefix(topic) {
                // Reference the user's question once. Replaying the prior reply
                // alongside it causes smaller models to copy that reply.
                referenceQuestion = topic
                break
            }
            memory += [Turn(role: "assistant", text: reply.text), Turn(role: "user", text: question.text)]
            prior = prior.dropLast(2)
        }
        turns = Array(memory.reversed()) + [current]
    }

    private(set) var referenceQuestion: String?
    var engineContext: [String: Any] {
        guard let document else { return [:] }
        var context: [String: Any] = ["sources": sources, "mode": document.task.rawValue]
        if let referenceQuestion { context["topic"] = referenceQuestion }
        return context
    }

    init(_ transcript: [Turn], tools: Bool = false, useSavedFiles: Bool = false) {
        turns = transcript
        guard !tools, var current = transcript.last, current.role == "user" else { return }
        let history = ChatContinuity.compact(transcript)
        turns = history
        if ChatContinuity.closes(current, after: history.dropLast().last) {
            let justAcknowledged = transcript.count >= 5 &&
                ChatContinuity.closes(transcript[transcript.count - 3], after: transcript[transcript.count - 4])
            current.text += justAcknowledged
                ? "\nAsk briefly what I would like to do next."
                : "\nRespond to my acknowledgment in a few words. No follow-up question."
            turns = [current]
            return
        }
        let query = Self.normalized(current.text)
        let words = Set(query.split(separator: " ").map(String.init))
        let task = Self.task(for: current.text)
        let details = task == .details
        if details && current.files.isEmpty && history.count > 1 && !ChatContinuity.canCopy(current.text) {
            turns[turns.count - 1].text += "\nAdd new information about the current topic. Skip the recap. If you have nothing to add, say so."
        }
        let users = history.filter { $0.role == "user" }
        let groups = users.map { $0.files.filter { $0.kind == .document } }.filter { !$0.isEmpty }
        guard let recent = groups.last else { return }

        let all = groups.flatMap { $0 }
        let priorUser = users.dropLast().last
        let priorAnswer = history.dropLast().last
        let priorWords = Self.normalized(priorUser?.text ?? "")
        let priorSources = priorAnswer?.documentReply?.files(in: history) ?? []
        // Before source links were saved, the attachment or the last file
        // question tells us which subject a short follow-up refers to.
        let followsFile = !priorSources.isEmpty || priorUser?.files.contains(where: { $0.kind == .document }) == true ||
            (priorAnswer?.toolActivity == nil && (priorWords.contains("document") ||
                Self.asksForDetails(priorWords, Set(priorWords.split(separator: " ").map(String.init)))))
        let crossFile = !words.isDisjoint(with: ["documents", "files", "attachments"]) ||
            (all.count > 1 && (followsFile || !current.files.isEmpty) && !words.isDisjoint(with: ["compare", "both", "differences"]))
        let named = all.filter {
            let title = Self.normalized(($0.name as NSString).deletingPathExtension)
            return title.count >= 3 && (" " + query + " ").contains(" " + title + " ")
        }
        let documents: [ChatAttachment]
        if crossFile { documents = all }
        else if !current.files.isEmpty { documents = recent }
        else if !named.isEmpty { documents = named }
        else { documents = priorSources.isEmpty ? recent : priorSources }
        let mixed = history.contains { $0.files.contains { $0.kind != .document } }
        let reference = !words.isDisjoint(with: ["document", "file", "page", "pdf", "statement", "invoice", "notice", "report", "attachment", "scan", "table"])
        let challenge = DocumentCheck.challenges(current.text)
        let userRequestsPriorAnswer = !words.isDisjoint(with: ["rewrite", "translate", "rephrase", "shorten", "expand", "continue"])
            || (words.contains("repeat") && current.files.isEmpty && ChatContinuity.canCopy(current.text))
            || (!challenge && (query.contains("your answer") || query.contains("your last") || query.contains("you said")))
        let focus = useSavedFiles || reference || !named.isEmpty || !current.files.isEmpty || crossFile || followsFile
        guard focus, !mixed, !userRequestsPriorAnswer else { return }

        document = DocumentReply(fileIDs: documents.map(\.id), task: task)
        if task != .overview, current.files.isEmpty, named.isEmpty, !crossFile {
            topic = Self.priorTopic(in: Array(history.dropLast()), files: documents.map(\.id), question: current.text)
        }
        current.files = []
        turns = [current]
    }

    func grounded(in history: [Turn], using retriever: DocumentRetriever, budget: Int) async throws -> ChatPrompt {
        guard var doc = document, let current = turns.last else { return self }
        let files = doc.files(in: history)
        let question = current.text
        let query = DocumentCheck.lookup(question, prior: topic)
        let context = try await retriever.retrieve(files: files, query: query, task: doc.task, budget: budget)
        doc.method = context.method
        doc.passages = context.passages
        var result = self
        result.setEvidence(doc, history: history)
        return result
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    static func task(for text: String) -> DocumentReply.Task {
        let query = normalized(text)
        if asksForOverview(query) { return .overview }
        return followUp(text) ? .details : .question
    }

    static func needsClarification(_ text: String) -> Bool {
        text.contains(where: { $0 == "?" || $0 == "？" }) &&
            text.allSatisfy { $0 == "?" || $0 == "？" || $0.isWhitespace }
    }

    static func asksForOverview(_ query: String) -> Bool {
        let words = Set(query.split(separator: " "))
        return !words.isDisjoint(with: ["summarize", "summarise", "overview", "summary"])
            || query.range(of: #"\b(?:what is|what s|whats) (?:the|this|that) (?:doc|document|file|pdf|letter|report)(?: about)?(?: please)?$"#,
                           options: .regularExpression) != nil
            || ["what is this", "what is this about"].contains(where: query.hasSuffix)
    }

    static func followUp(_ text: String) -> Bool {
        let query = normalized(text)
        return asksForDetails(query, Set(query.split(separator: " ").map(String.init)))
    }

    static func asksForDetails(_ query: String, _ words: Set<String>) -> Bool {
        guard words.count <= 18 else { return false }
        // Remove an object that only points back to the conversation. Keep
        // named subjects such as “tell me more about the payment deadline”.
        if let end = query.range(of: #" (?:about|on|of) (?:it|that|this|them|(?:this|that|the) (?:doc|document|file|pdf|letter|report))(?: please)?$"#,
                                 options: .regularExpression) {
            let request = String(query[..<end.lowerBound])
            return asksForDetails(request, Set(request.split(separator: " ").map(String.init)))
        }
        if !words.isDisjoint(with: ["important","main","key","other"]),
           !words.isDisjoint(with: ["information","info","points","facts","details"]),
           words.isSubset(of: ["what","which","are","the","some","of","other","key","main","important","information",
                               "info","facts","points","details","is","in","here","there","like","document","this","file"]) {
            return true
        }
        guard words.isSubset(of: ["the","tell","me","show","give","so","what","are","some","all","can","you","please",
                                   "more","it","about","this","document","details","specifics","specific","breakdown",
                                   "else","break","down","go","deeper","information","info","elaborate"]) else { return false }
        return ["details", "specifics", "breakdown", "specific details", "tell me more", "what else",
                "break it down", "go deeper", "more information", "more info", "elaborate"].contains { query.hasSuffix($0) }
    }
}
