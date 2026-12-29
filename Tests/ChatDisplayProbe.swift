import SwiftUI

/// Real local worker + native Chat view. Compare the app's streamed transcript with
/// a separate non-streaming client using the same deterministic prompts.
@main @MainActor
struct ChatDisplayProbe {
    struct CheckFailed: Error { let message: String }

    static func main() async throws {
        _ = NSApplication.shared
        for path in CommandLine.arguments.dropFirst() {
            guard let model = Model(URL(fileURLWithPath: path).standardizedFileURL) else {
                throw CheckFailed(message: "Invalid model folder \(path)")
            }
            try await check(model)
        }
    }

    static func check(_ model: Model) async throws {
        let desk = Workspace()
        desk.models = [model]
        desk.selected = model.id
        desk.port = Int.random(in: 49152...61000)
        desk.limit = 128
        guard desk.canLoad else { throw CheckFailed(message: "MLX setup required") }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 880),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let view = NSHostingView(rootView: ChatView().environmentObject(desk)
            .frame(width: 820, height: 880).background(Color(nsColor: .textBackgroundColor)))
        window.contentView = view
        window.layoutIfNeeded()
        defer { desk.stop() }
        var original = [[String: String]]()
        let prompts = [
            "Write a short Markdown answer about apples. Start with a level 2 heading, then two bullet points with bold keywords, then a fenced Python code sample. No other text.",
            "In one short sentence, what was the topic of my previous question?"
        ]
        for (index, prompt) in prompts.enumerated() {
            desk.prompt = prompt
            desk.send()
            let deadline = Date().addingTimeInterval(90)
            while desk.problem == nil && (desk.turns.count < (index + 1) * 2 || desk.streaming) {
                guard Date() < deadline else { throw CheckFailed(message: "Chat timed out") }
                try await Task.sleep(for: .milliseconds(25))
            }
            if let error = desk.problem { throw CheckFailed(message: error) }
            original.append(["role": "user", "content": prompt])
            let reference = try await api(desk, messages: original)
            original.append(["role": "assistant", "content": reference.text])
            guard !reference.text.isEmpty, original.count == desk.turns.count,
                  zip(original, desk.turns).allSatisfy({ message, turn in
                      message["role"] == turn.role && message["content"]!.utf8.elementsEqual(turn.text.utf8)
                  }),
                  desk.turns.last?.hitReplyLimit == reference.limited else {
                throw CheckFailed(message: "\(model.title) transcript diverged at message \(index + 1)")
            }
            if index == 0 {
                try await Task.sleep(for: .milliseconds(250))
                view.layoutSubtreeIfNeeded()
                guard let pixels = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    throw CheckFailed(message: "Could not snapshot native view")
                }
                view.cacheDisplay(in: view.bounds, to: pixels)
                let destination = Bundle.main.bundleURL.appendingPathComponent(model.key + ".png")
                try pixels.representation(using: .png, properties: [:])!.write(to: destination)
            }
        }
        desk.stop()
        for _ in 0..<100 where !desk.idle { try await Task.sleep(for: .milliseconds(50)) }
        guard desk.idle else { throw CheckFailed(message: "Test server still busy") }
        print("PASS \(model.title), native Chat and independent API client match byte for byte on both turns")
    }

    static func api(_ desk: Workspace, messages: [[String: String]]) async throws -> (text: String, limited: Bool) {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: desk.endpoint + "/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + desk.key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": desk.servingName, "messages": messages, "stream": false, "max_tokens": desk.limit
        ])
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (root["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: String],
              let text = message["content"] else { throw CheckFailed(message: "API comparison failed") }
        return (text, choice["finish_reason"] as? String == "length")
    }
}
