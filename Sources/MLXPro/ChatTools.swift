import Foundation

/// Only display metadata belongs in history. Arguments and provider payloads
/// stay out of the transcript and the next model prompt.
struct ChatToolUse: Codable, Identifiable {
    enum State: String, Codable {
        case review, approved, running, completed, failed, interrupted, declined
    }
    var id = UUID()
    let name: String
    var state: State
    var milliseconds: Int?
    var localClock = false
}

/// A read-only, on-device tool for stand-alone local date and time requests.
/// Match the whole request so quotes, documents, time-zone conversions and
/// compound instructions still reach the model.
enum MacClock {
    enum Reading { case date, time, both }

    static func request(_ text: String) -> Reading? {
        guard text.utf8.count <= 200 else { return nil }
        let query = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "?!.")))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "what's ", with: "what is ")
            .replacingOccurrences(of: "today's ", with: "today ")
            .replacingOccurrences(of: "todays ", with: "today ")
            .replacingOccurrences(of: #"^please |,? please$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?:(?:can|could|would) you )?(?:tell me|show me|give me) "#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #" (?:right now|now|on my mac|locally)$"#, with: "", options: .regularExpression)
        if query.range(of: #"^what (?:day(?: of the week)?|weekday|date|time) (?:is it|it is)(?: today)?$"#, options: .regularExpression) != nil {
            return query.hasPrefix("what time ") ? .time : .date
        }
        let subject = query.replacingOccurrences(of: #"^(?:what (?:is )?)?(?:the )?(?:today |current |local )?"#, with: "", options: .regularExpression)
        switch subject {
        case "date", "day", "day of the week", "weekday", "date today", "day is today",
             "day of the week is today", "date is today", "day today", "weekday is today", "today":
            return .date
        case "time", "time is it", "time is it here": return .time
        case "date and time", "time and date", "date and time is it", "time and date is it": return .both
        default: return nil
        }
    }

    static func read(_ reading: Reading, now: Date = Date(), zone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "EEEE, MMMM d, yyyy"
        let date = formatter.string(from: now)
        formatter.dateFormat = "h:mm a z"
        let time = formatter.string(from: now)
        switch reading {
        case .date: return "Today is \(date)."
        case .time: return "It’s \(time)."
        case .both: return "It’s \(time) on \(date)."
        }
    }
}

extension Turn {
    mutating func beginReview(_ proposal: ToolProposal, label: String) {
        if toolActivity == nil { toolActivity = [] }
        toolActivity?.append(ChatToolUse(id: proposal.id, name: label, state: .review))
    }

    mutating func updateTool(_ id: UUID, to state: ChatToolUse.State, milliseconds: Int? = nil) {
        guard var calls = toolActivity, let last = calls.indices.last, calls[last].id == id else { return }
        calls[last].state = state
        calls[last].milliseconds = milliseconds
        toolActivity = calls
    }
}

extension Workspace {
    func answerFromClock(_ reading: MacClock.Reading, text: String) {
        let answer = MacClock.read(reading)
        let use = ChatToolUse(name: "Mac clock", state: .completed, localClock: true)
        turns.append(Turn(role: "user", text: text))
        turns.append(Turn(role: "assistant", text: answer, toolActivity: [use]))
        prompt = ""
        chosenConnections.removeAll()
        tokens = 0
        saveConversation()
    }
}
