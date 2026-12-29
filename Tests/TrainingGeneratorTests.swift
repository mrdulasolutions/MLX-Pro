// swiftc -parse-as-library Sources/MLXPro/{ChatStream,TextQuality,TrainingGenerator}.swift Tests/TrainingGeneratorTests.swift -o .build/TrainingGeneratorTests
import Foundation

@main
struct TrainingGeneratorTests {
    struct Failure: Error { let label: String }
    static func check(_ test: Bool, _ label: String) throws {
        if !test { throw Failure(label: label) }
    }

    static func main() async throws {
        let source = "The project name is Apricot. Alan will deliver the first report on June 10."
        let notes = String(repeating: "Résumé. ☕️\n\(source)\n\n", count: 100) + "Tail."
        let chunks = TrainingGenerator.chunks(notes)
        try check(chunks.count > 1 && chunks.allSatisfy { $0.utf8.count <= 2_400 }, "bounded text")
        try check(chunks.joined().filter { !$0.isWhitespace } == notes.filter { !$0.isWhitespace }, "no lost text")
        let symbols = String(repeating: "🥭", count: 1_000)
        try check(TrainingGenerator.chunks(symbols).joined() == symbols, "Unicode boundary")
        try check(TrainingGenerator.chunks("   \n ").isEmpty, "whitespace only")
        let fields = TrainingGenerator.statements(in: source + "\nThe project name is Apricot.")
        try check(fields.count == 2 && fields.allSatisfy(source.contains), "source sentences and duplicates")
        let focus = TrainingGenerator.candidates(in: source, goal: "First report", count: 1)
        try check(focus.first == fields.last, "prefer matching source material")
        let code = "U013401L257830B203451X630907J80941ABC"
        try check(TrainingGenerator.candidates(in: code, goal: "", count: 2).isEmpty, "long isolated code skipped")
        try check(TextQuality.suspectLayer("Report\n" + code) && !TextQuality.suspectLayer("Total due $4,520"), "check damaged layers")
        try check(TextQuality.loops("ULOB" + String(repeating: "002DUL", count: 12)) &&
                  !TextQuality.loops(String(repeating: "-", count: 100)), "guard repeated text only")
        let header = "| City | Count |", row = "| Denver | 17 |"
        let grid = header + String(repeating: "\n" + row, count: 300)
        let blocks = TrainingGenerator.documentChunks("Introduction\n" + grid + "\nClosing")
        try check(blocks.first == "Introduction" && blocks.last == "Closing" && blocks.count > 3 &&
                  blocks.dropFirst().dropLast().allSatisfy { $0.hasPrefix(header) && $0.utf8.count <= 2400 },
                  "long tables retain headings and whole rows")
        try check(TrainingGenerator.statements(in: header + "\n" + row + "\n| Miami |  |") == [header + "\n" + row],
                  "table answer keeps headings and skips blank cells")

        let question = "What is the project name?"
        func parse(_ raw: String) -> String? { TrainingGenerator.parseQuestion(raw, answer: source) }
        try check(parse("<think>Unreviewed question?</think>\n**Q: \(question)**") == question, "thoughts and formatting")
        try check(parse("reasoning</think> 1. \(question)") == question, "template strips opening tag")
        try check(parse("Question: 何時ですか？") == "何時ですか？", "Unicode punctuation")
        for invalid in ["", "Error: failed?", "Sorry, I can't read this?", "Only a statement.",
                        "What time?\nA: 8", "<think>What time?", "Two? Questions?", "<tool_call>Why?",
                        "Why does the report cost $19?"] {
            try check(parse(invalid) == nil, "malformed output")
        }

        let request = try TrainingGenerator.request(answer: fields[0], goal: "Keep it simple.", port: 8714,
                                                    model: "test-model", key: "test-key")
        try check(request.url?.absoluteString == "http://127.0.0.1:8714/v1/chat/completions", "loopback")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let messages = body["messages"] as! [[String: String]]
        try check(Set(body.keys) == ["stream", "messages", "model", "max_tokens"], "no tools")
        try check(messages.count == 1 && messages[0]["role"] == "user" &&
                  messages[0]["content"]!.contains(fields[0]) && !messages[0]["content"]!.contains("test-key"), "no history or key")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await TrainingGenerator.generate(excerpt: source, goal: "", count: 2, port: 0,
                                                        model: "test-model", key: "test-key")
        }
        do {
            _ = try await task.value
            throw Failure(label: "expected cancellation")
        } catch is CancellationError {}
        print("PASS source splitting, draft parser, isolated request and cancellation")

        if CommandLine.arguments.contains("--live") {
            try await transport()
            try await live(source)
        }
    }

    // A private HTTP fixture verifies that even an authenticated redirect
    // cannot replay the notes, and cancellation interrupts a stalled stream.
    static func transport() async throws {
        let server = Process(), output = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-IBu", "-c", #"""
        from http.server import HTTPServer, BaseHTTPRequestHandler
        import json, time
        class Fixture(BaseHTTPRequestHandler):
            def log_message(self, *args): pass
            def do_POST(self):
                sent = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                if self.path != "/v1/chat/completions":
                    print("forwarded")
                    return
                print(sent["model"])
                if sent["model"] == "redirect":
                    self.send_response(307)
                    self.send_header("Location", "/untrusted")
                    self.end_headers()
                else:
                    self.send_response(200)
                    self.send_header("Content-Type", "text/event-stream")
                    self.end_headers()
                    self.wfile.write(b'data: {"choices":[{"index":0,"delta":{"content":"Question?"}}]}\n\n')
                    if sent["model"] == "stall":
                        time.sleep(8)
        server = HTTPServer(("127.0.0.1", 0), Fixture)
        print(server.server_port)
        server.serve_forever()
        """#]
        server.standardOutput = output
        try server.run()
        defer {
            if server.isRunning { server.terminate() }
            server.waitUntilExit()
        }
        var lines = output.fileHandleForReading.bytes.lines.makeAsyncIterator()
        guard let first = try await lines.next(), let port = Int(first) else { throw Failure(label: "HTTP fixture") }
        func draft(_ action: String) async throws -> [TrainingDraft] {
            try await TrainingGenerator.generate(excerpt: "A private sentence.", goal: "", count: 1,
                                                 port: port, model: action, key: "temporary")
        }
        for action in ["redirect", "incomplete"] {
            do {
                _ = try await draft(action)
                throw Failure(label: "unexpected success")
            } catch is TrainingGenerator.Failure {}
            try check(try await lines.next() == action, "no redirect")
        }
        let task = Task { try await draft("stall") }
        try check(try await lines.next() == "stall", "slow request sent")
        let clock = ContinuousClock()
        let start = clock.now
        task.cancel()
        do {
            _ = try await task.value
            throw Failure(label: "expected cancellation")
        } catch is CancellationError {}
        try check(clock.now - start < .seconds(3), "fast cancellation")
        print("PASS no redirects, incomplete streams rejected, active request cancelled")
    }

    // Optional smoke test with an installed text model, a throwaway loopback
    // server and an isolated home. No credentials are put in arguments or logs.
    static func live(_ source: String) async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: home) }
        let support = files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let legacy = support.appendingPathComponent("Brasswing")
        let root = files.fileExists(atPath: legacy.path) ? legacy : support.appendingPathComponent("MLX Pro")
        let worker = Process(), output = Pipe()
        worker.executableURL = root.appendingPathComponent("Engine-0.33/bin/python")
        worker.arguments = ["-IBu", "Runtime/engine.py", "serve",
                            root.appendingPathComponent("Models/mlx-community--Qwen3-0.6B-4bit").path, "0"]
        worker.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        worker.standardOutput = output
        worker.standardInput = FileHandle.nullDevice
        try worker.run()
        defer {
            if worker.isRunning { worker.terminate() }
            worker.waitUntilExit()
        }
        for try await line in output.fileHandleForReading.bytes.lines {
            guard let msg = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  msg["event"] as? String == "ready" else { continue }
            let drafts = try await TrainingGenerator.generate(excerpt: source, goal: "", count: 2,
                                                              port: msg["port"] as! Int, model: msg["model"] as! String,
                                                              key: msg["key"] as! String)
            try check(!drafts.isEmpty && drafts.count <= 2 && drafts.allSatisfy { source.contains($0.answer) },
                      "real local generation")
            print("PASS Qwen produced \(drafts.count) drafts with exact answers")
            return
        }
        throw Failure(label: "The local test model did not start.")
    }
}
