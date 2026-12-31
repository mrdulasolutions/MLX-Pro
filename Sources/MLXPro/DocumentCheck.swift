import Foundation
import NaturalLanguage

/// Resolve a challenge against a question from this exact source. Prior model
/// output and the user's proposed correction are never used as source text.
enum DocumentCheck {
    struct Finding {
        let text: String
        let note: String?
    }

    static func asksAgain(_ text: String) -> Bool {
        let words = ChatPrompt.normalized(text).split(separator: " ")
            .filter { !["ok", "okay", "please", "just", "now"].contains($0) }
        return ["answer the question", "answer my question", "answer my last question",
                "try again", "you didn t answer my question"].contains(words.joined(separator: " "))
    }

    static func challenges(_ text: String) -> Bool {
        let q = ChatPrompt.normalized(text)
        guard !q.isEmpty else { return false }
        if ["rewrite ", "translate ", "repeat ", "rephrase ", "shorten "].contains(where: q.hasPrefix) { return false }
        return ["are you sure", "is that right", "is that correct", "is that true", "double check", "check again",
                "verify that", "verify your answer", "recheck", "that s wrong", "that is wrong", "you said",
                "it says", "it states", "it reads", "the document says", "the file says", "the letter says",
                "you missed", "you re wrong", "look again", "check your answer"].contains {
            (" " + q + " ").contains(" " + $0 + " ")
        }
    }

    static func subject(_ turns: [Turn], files: [UUID] = [], collection: String? = nil) -> String? {
        var i = turns.count
        while i >= 2, turns.count - i < 10 {
            let request = turns[i - 2], reply = turns[i - 1]
            guard request.role == "user", reply.role == "assistant", !reply.repeating,
                  let doc = reply.documentReply, doc.collection == collection,
                  !files.isEmpty || collection != nil, Set(doc.fileIDs) == Set(files) else { break }
            if !ChatPrompt.needsClarification(request.text) && !asksAgain(request.text) &&
                (!challenges(request.text) || !terms(request.text).isEmpty) {
                return String(request.text.prefix(320))
            }
            i -= 2
        }
        return nil
    }

    static func lookup(_ question: String, prior: String?) -> String {
        guard let prior else { return question }
        if asksAgain(question) { return prior }
        if challenges(question) {
            if terms(question).isEmpty { return prior }
            if !correction(question) { return question }
        }
        let joined = prior + "\n" + question
        return joined.utf8.count <= 4096 ? joined : question
    }

    private static func correction(_ question: String) -> Bool {
        let q = ChatPrompt.normalized(question)
        return ["says","states","reads","you said","you missed"].contains { q.contains($0) }
    }

    private static func asksCurrentStatus(_ words: Set<Substring>) -> Bool {
        !words.isDisjoint(with: ["now","currently","today","still"]) &&
        !words.isDisjoint(with: ["is","are","does","has","have","status","valid","active"]) &&
        words.isDisjoint(with: ["explain","rewrite","compare","list","summarize","calculate"])
    }

    private static let filler: Set<String> = [
        "a","an","the","and","or","be","is","are","was","were","for","of","in","with","from","about","at",
        "what","do","does","did","has","have","tell","give","me","show","this","that","their","they","there",
        "it","its","i","my","your","you","our","us","we","now","today","still","currently","right","so","yes","no",
        "ok","okay","sure","can","please","says","said","states","reads","answer","correct","check","again",
        "verify","double","recheck","true","wrong","document","file","letter","to","s","here","like","look"
    ]
    private static func terms(_ text: String) -> Set<String> {
        Set(ChatPrompt.normalized(text).split(separator: " ").map(String.init)).subtracting(filler)
    }

    private struct Field {
        let location: String
        let group: String
        let name: String
        let value: String
        var words: Set<String> { terms(group + " " + name) }
        var line: String { (group.isEmpty ? "" : group + " › ") + name + ": " + value }
        var binary: Bool { ["yes", "no", "true", "false"].contains(ChatPrompt.normalized(value)) }
    }

    // A date on a letter can differ from the date an event took effect.
    // Match the event in the field label, never the first date on the page.
    private static func datedRows(_ query: String, fields: [Field]) -> [Field] {
        let keys = terms(query)
        guard !keys.isDisjoint(with: ["when", "date", "dates"]) else { return [] }
        let event = keys.subtracting(["when", "date", "dates", "get", "got", "receive", "received", "on"])
        guard !event.isEmpty else { return [] }
        let dates = fields.filter { $0.words.contains("date") && $0.value.contains(where: \.isNumber) }
        // Let the normal chat engine handle a single unambiguous date.
        guard dates.count > 1 else { return [] }
        return dates.filter { event.isSubset(of: $0.words) }
    }

    // Keep the OCR string verbatim. Offer a reading only for a unique
    // single-letter substitution in a full month/day/year on a scan.
    private static func possibleDate(_ text: String) -> String? {
        guard let match = text.wholeMatch(of: #/([A-Za-z]{5,9}) ([0-9]{1,2}), ([0-9]{4})/#),
              let day = Int(match.2), let year = Int(match.3) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let word = match.1.lowercased()
        let names = formatter.monthSymbols.filter {
            $0.count == word.count && zip($0.lowercased(), word).filter { $0.0 != $0.1 }.count == 1
        }
        guard names.count == 1, let name = names.first, let month = formatter.monthSymbols.firstIndex(of: name),
              DateComponents(year: year, month: month + 1, day: day).isValidDate(in: Calendar(identifier: .gregorian))
        else { return nil }
        return "\(name) \(day), \(year)"
    }

    // Only bind adjacent lines within a single page/passage. Never infer a
    // column from a flattened multi-column row or a second document.
    private static func fields(_ item: (label: String, text: String)) -> [Field] {
        let lines = item.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var output = [Field](), section = ""
        var i = 0
        while i < lines.count {
            let line = lines[i]
            i += 1
            guard let separator = line.firstIndex(of: ":"), !line.contains("|"), !line.contains("\t"),
                  !line.contains("://"), line.count <= 200 else { section = ""; continue }
            let name = line[..<separator].trimmingCharacters(in: .whitespaces)
            guard (2...80).contains(name.count), name.contains(where: \.isLetter) else { section = ""; continue }
            var value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            if value.isEmpty {
                section = ""
                guard i < lines.count, !lines[i].isEmpty else { continue }
                if lines[i].contains(":") {
                    if !lines[i].hasSuffix(":") { section = name }
                    continue
                }
                value = lines[i]
                i += 1
            }
            guard value.count <= 112, !value.contains("|"), !value.contains("\t"), !value.contains(":") else { continue }
            if !terms(name).subtracting(["name","id","number","identifier","telephone","phone","email","address"]).isEmpty {
                section = ""
            }
            output.append(Field(location: item.label, group: section, name: name, value: value))
        }
        return output
    }

    private static func identifiers(_ query: String, fields: [Field]) -> [Field]? {
        let tokens = terms(query)
        let idsOnly: Set<String> = ["id","identifier","ein","tin"]
        let words = Set(ChatPrompt.normalized(query).split(separator: " "))
        guard tokens.count <= 6, !tokens.isDisjoint(with: idsOnly.union(["number"])),
              !words.isDisjoint(with: ["what","which","give","tell","show","list","find"]) || words.count <= 3,
              words.isDisjoint(with: ["how","why","when","explain","update","change","replace","request",
                                     "compare","renew","apply","get","use","valid","many","check","verify"]) else { return nil }
        let qualifiers = tokens.subtracting(idsOnly).subtracting(["number","list","find"])
        if tokens.isDisjoint(with: idsOnly) && qualifiers.isEmpty { return nil }
        let ids = fields.filter { field in
            let label = terms(field.name)
            guard field.value.count <= 60, field.value.contains(where: \.isNumber) else { return false }
            if tokens.contains("ein") { return label.contains("ein") || (label.contains("employer") && !label.isDisjoint(with: ["id","identifier","identification"])) }
            if tokens.contains("tin") { return label.contains("tin") || label.isSuperset(of: ["taxpayer","identification"]) }
            return tokens.isDisjoint(with: idsOnly) ? label.contains("number") : !label.isDisjoint(with: idsOnly)
        }
        let exact = ids.filter { qualifiers.isSubset(of: $0.words) }
        if !exact.isEmpty { return exact }
        // An unrecognized qualifier is never a reason to assert that the only
        // available ID is the one requested.
        if !tokens.isDisjoint(with: ["id","identifier"]) && ids.count > 1 { return ids }
        return tokens.isDisjoint(with: idsOnly) ? nil : []
    }

    private static func sentences(_ evidence: [(label: String, text: String)],
                                  about keys: Set<String>) -> [(String, String)] {
        guard !keys.isEmpty else { return [] }
        var lines = [(String, String, Int)]()
        for item in evidence {
            let text = item.text
            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = text
            for span in tokenizer.tokens(for: text.startIndex..<text.endIndex) {
                let sentence = String(text[span]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard sentence.count <= 660, sentence.split(whereSeparator: \.isWhitespace).count >= 6 else { continue }
                let overlap = terms(sentence).intersection(keys).count
                guard overlap >= min(2, keys.count) else { continue }
                lines.append((item.label, sentence, overlap))
            }
        }
        let best = lines.map(\.2).max() ?? 0
        return lines.filter { $0.2 == best }.prefix(3).map { ($0.0, $0.1) }
    }

    static func review(question: String, previous: String?, document: DocumentReply,
                       files: [ChatAttachment]) -> Finding? {
        guard document.task != .overview else { return nil }
        let evidence = document.evidence(in: files)
        guard !evidence.isEmpty else { return nil }
        let fields = evidence.flatMap(Self.fields)
        let request = asksAgain(question) ? previous ?? question : question
        let dates = datedRows(request, fields: fields)
        if !dates.isEmpty {
            let lines = dates.map { $0.location + "\n" + $0.line }
            var hint: String?
            if dates.count > 1 {
                hint = "I found more than one matching date. Check each label."
            } else if files.contains(where: { ($0.pdf?.scans ?? 0) > 0 }),
                      let reading = possibleDate(dates[0].value) {
                hint = "This may read “\(reading)”. Check the original scan. The text below is unchanged."
            }
            return Finding(text: lines.joined(separator: "\n\n"), note: hint)
        }
        let dispute = challenges(question)
        let subject = dispute && (terms(question).isEmpty || correction(question)) ? previous ?? question : question
        let keys = terms(subject)
        let words = Set(ChatPrompt.normalized(subject).split(separator: " "))
        let current = asksCurrentStatus(words)
        var rows = [(String, String)]()
        var note: String?
        func include(_ list: [Field]) {
            for field in list { rows.append((field.location, field.line)) }
        }

        if document.task == .details {
            guard previous == nil, fields.count >= 3 else { return nil }
            let facts = fields.filter { $0.binary || !$0.words.isDisjoint(with: ["date","status","required","expires","period"]) }
            guard facts.count >= 2 else { return nil }
            include(facts)
            note = "These are the key fields I found. Check the original for other terms."
        } else {
            let focus = terms(question)
            let disputed = fields.filter { !$0.words.isEmpty && $0.words.isSubset(of: focus) }
            if dispute { include(disputed) }
            if let ids = identifiers(subject, fields: fields) {
                if !rows.isEmpty {
                    note = "I checked the label you mentioned. Here’s its value in the file."
                } else if let first = ids.first {
                    include(ids)
                    let qualifiers = keys.subtracting(["id","identifier","number","tin","ein"])
                    if ids.count > 1 { note = "I found more than one number. Check the labels before you use one." }
                    else if !qualifiers.isSubset(of: first.words) { note = "I can’t confirm this is the ID you asked for. This is the label in the file." }
                } else {
                    return Finding(text: "I couldn’t match that ID to a label in the selected text. Check the original file.", note: nil)
                }
            } else if dispute || current {
                let predicates: Set<String> = ["approved","valid","status","active","eligible","exempt","expired","licensed"]
                let status = current && !keys.isDisjoint(with: predicates)
                let statements = sentences(evidence, about: keys)
                let subjectWords = keys.subtracting(predicates)
                let statusLabels: Set<String> = ["status","expiry","expiration","expires","validity","effective"]
                let related = fields.filter { field in
                    let labels = field.words
                    guard !labels.isEmpty, !keys.isEmpty else { return false }
                    if status && !labels.isDisjoint(with: statusLabels) {
                        if subjectWords.isEmpty || !labels.isDisjoint(with: subjectWords) { return true }
                        // A dated field without a subject can help for one form,
                        // never as a proxy for another source or another status.
                        return evidence.count == 1 && statements.isEmpty &&
                            labels.subtracting(statusLabels.union(["issue","date","issued"])).isEmpty &&
                            subjectWords.isSubset(of: terms(evidence[0].text))
                    }
                    return labels.isSubset(of: keys) || keys.isSubset(of: labels)
                }
                include(related)
                rows += statements
                if status && rows.isEmpty {
                    return Finding(text: "I couldn’t verify current status from the selected text. Check a recent record from the issuer.", note: nil)
                }
                if current && !rows.isEmpty {
                    let lead = !disputed.isEmpty && dispute ? "I checked the field you mentioned. Each value applies to its own label." :
                        dispute ? "I checked the source again." : "This is what the document says."
                    note = lead + " It can’t confirm whether anything has changed since then."
                } else if dispute {
                    note = "I checked the source again. Each value applies to its own label."
                }
            } else {
                // An exact named yes/no field is safer to quote than to let a
                // model copy a value from a neighboring field.
                include(disputed.filter { $0.binary && $0.words == focus })
            }
        }
        guard !rows.isEmpty else {
            if dispute {
                return Finding(text: "I couldn’t verify that from the selected text. Which line or field should I check?",
                               note: nil)
            }
            return nil
        }
        var seen = Set<String>(), location = "", result = [String]()
        for (label, text) in rows where seen.insert(label + "\n" + text).inserted {
            if location != label { result.append((result.isEmpty ? "" : "\n") + label); location = label }
            result.append(text)
        }
        return Finding(text: result.joined(separator: "\n"), note: note)
    }
}
