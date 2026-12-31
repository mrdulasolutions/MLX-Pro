import Foundation

/// Applies only to the prompt sent by native Chat. History keeps the actual
/// user text, attachments and replies, including chats saved by older builds.
enum ChatContinuity {
    private static let acknowledgments: Set<String> = [
        "ok", "okay", "got it", "understood", "thanks", "thank you", "ok thanks", "okay thanks",
        "sounds good", "makes sense", "all right", "alright", "great thanks"
    ]

    static func acknowledgment(_ text: String) -> Bool {
        guard text.utf8.count <= 64 else { return false }
        let value = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return acknowledgments.contains(value.trimmingCharacters(in: CharacterSet(charactersIn: "!.,")))
    }

    // "OK" can answer a question. Leave these exchanges in context, and
    // never interpret a short response as consent to run a tool.
    static func closes(_ request: Turn, after prior: Turn?) -> Bool {
        guard request.role == "user", request.files.isEmpty, acknowledgment(request.text),
              let prior, prior.role == "assistant", prior.offeredConnections == nil,
              prior.toolActivity == nil, prior.toolUses == nil, !prior.hitReplyLimit else { return false }
        let tail = prior.text.suffix(280).lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "*_\"'”’")))
        return !tail.hasSuffix("?") && !tail.hasSuffix("？") &&
            !["let me know if", "would you like", "say ok", "say “ok", "reply with", "please confirm",
              "shall i", "do you want"].contains(where: tail.contains)
    }

    static func canCopy(_ text: String) -> Bool {
        let query = ChatPrompt.normalized(text)
        if ["don t repeat", "do not repeat", "stop repeating", "without repeating", "no repeat"].contains(where: query.contains) {
            return false
        }
        let words = Set(query.split(separator: " "))
        return !words.isDisjoint(with: ["repeat", "verbatim", "quote", "copy", "unchanged", "recite"])
            || text.contains("```")
    }

    static func plain(_ turn: Turn) -> Bool {
        turn.role == "assistant" && turn.toolActivity == nil && turn.toolUses == nil &&
            turn.offeredConnections == nil && turn.documentReply?.isExcerpt != true
    }

    static func copiedLastAnswer(_ turns: [Turn]) -> Bool {
        guard turns.count >= 4 else { return false }
        let end = turns.count
        let earlier = turns[end - 4], prior = turns[end - 3], request = turns[end - 2], answer = turns[end - 1]
        guard earlier.role == "user", request.role == "user", plain(prior), plain(answer),
              !canCopy(request.text), !prior.repeating, !answer.repeating,
              copied(answer.text, previous: prior.text) else { return false }
        return ChatPrompt.normalized(earlier.text) != ChatPrompt.normalized(request.text) ||
            acknowledgment(request.text) || ChatPrompt.followUp(request.text)
    }

    // A completed duplicate gets one more attempt on this same model.
    // Document questions have source checks instead. Tools are never replayed.
    static func retry(_ turns: [Turn]) -> ChatPrompt? {
        guard let answer = turns.last, answer.firstAttempt == nil, answer.documentReply == nil,
              !answer.hitReplyLimit, copiedLastAnswer(turns) else { return nil }
        var prompt = ChatPrompt(Array(turns.dropLast()))
        guard prompt.document == nil, let request = prompt.turns.last, request.files.isEmpty else { return nil }
        // Keep previous questions, files and roles. Give the model a different
        // task without turning any of its own text into user instructions.
        let guide = ChatPrompt.followUp(turns[turns.count - 2].text)
            ? "Give one new example or detail. If you have nothing new to add, say so briefly."
            : "Answer only my latest message. Skip the recap. If unclear, ask one short question."
        prompt.turns[prompt.turns.count - 1].text = guide + "\n\n" + request.text
        return prompt
    }

    static func compact(_ history: [Turn]) -> [Turn] {
        var result = [Turn]()
        for turn in history {
            if plain(turn), result.count >= 3, let request = result.last, request.role == "user",
               request.files.isEmpty {
                let prior = result[result.count - 2]
                if closes(request, after: prior) ||
                    (plain(prior) && !canCopy(request.text) && turn.documentReply == nil &&
                     copied(turn.text, previous: prior.text)) {
                    result.removeLast()
                    continue
                }
            }
            result.append(turn)
        }
        return result
    }

    // A matching short fact can be right. Use a stricter threshold than the
    // source-backed document check since ordinary Chat cannot verify facts.
    static func copied(_ text: String, previous: String) -> Bool {
        guard text.prefix(48).count == 48, previous.prefix(48).count == 48,
              !text.contains("```"), !previous.contains("```") else { return false }
        if text == previous { return true }
        // Avoid treating a change of currency or sign as formatting.
        let symbols = CharacterSet(charactersIn: "$£€¥%+−-<>=")
        func values(_ string: String) -> [String] {
            string.unicodeScalars.split { !symbols.contains($0) && !CharacterSet.decimalDigits.contains($0) }
                .map(String.init)
        }
        return values(text) == values(previous) && DocumentReply.repeated(text, previous: previous)
    }
}
