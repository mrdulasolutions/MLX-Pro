import Foundation

struct ToolProposal: Decodable, Identifiable {
    let id: UUID
    let tool: String
    let arguments: String
}

struct ToolResultEvent: Decodable {
    let tool: String
    let success: Bool
    let duration_ms: Int
}

/// Client for MLX Pro's text-only SSE endpoint. Only content enters the transcript.
/// Model metadata and completion state never become part of the Markdown source.
struct ChatStream {
    enum End: String, Decodable {
        case stop, length
    }

    enum StreamError: LocalizedError {
        case malformed, incomplete, rejected(String)
        var errorDescription: String? {
            switch self {
            case .malformed: "The local server sent an invalid chat event."
            case .incomplete: "The connection ended before the reply finished."
            case .rejected(let reason): reason
            }
        }
    }

    private struct Packet: Decodable {
        struct Failure: Decodable { let message: String }
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
                let mlx_tool: String?
                let mlx_proposal: ToolProposal?
                let mlx_tool_result: ToolResultEvent?
            }
            let index: Int
            let delta: Delta
            let finish_reason: End?
        }
        let error: Failure?
        let choices: [Choice]?
    }

    private(set) var done = false
    private(set) var activity: String?
    private(set) var proposal: ToolProposal?
    private(set) var toolResult: ToolResultEvent?
    private(set) var finish: End?

    // The bundled server emits one JSON data line per event. AsyncBytes.lines
    // assembles UTF-8 and line boundaries independently of network packet size.
    mutating func read(_ line: String) throws -> String? {
        activity = nil
        proposal = nil
        toolResult = nil
        guard !done else { throw StreamError.malformed }
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            guard finish != nil else { throw StreamError.incomplete }
            done = true
            return nil
        }
        guard let packet = try? JSONDecoder().decode(Packet.self, from: Data(payload.utf8)) else {
            throw StreamError.malformed
        }
        if let error = packet.error { throw StreamError.rejected(error.message) }
        guard let choices = packet.choices else { throw StreamError.malformed }
        if choices.isEmpty { return nil }  // Usage-only event
        guard finish == nil, let choice = choices.first(where: { $0.index == 0 }) else {
            throw StreamError.malformed
        }
        finish = choice.finish_reason
        activity = choice.delta.mlx_tool
        proposal = choice.delta.mlx_proposal
        toolResult = choice.delta.mlx_tool_result
        return choice.delta.content
    }

    func completed() throws -> End {
        guard done, let finish else { throw StreamError.incomplete }
        return finish
    }
}
