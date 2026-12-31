import SwiftUI

@main @MainActor
struct ChatRecoveryProbe {
    static let dir = Bundle.main.bundleURL
    static func check(_ result: Bool, _ label: String) throws {
        if !result { throw ChatFailure(label) }
    }

    static func wait(_ d: Workspace, _ done: () -> Bool) async throws {
        for _ in 0..<2400 {
            if let problem = d.problem { throw ChatFailure(problem) }
            if done() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw ChatFailure("Timed out waiting for chat")
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL \(error.localizedDescription)"); exit(1) }
    }

    static func snapshot(_ d: Workspace, _ name: String) async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 670, height: 615),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let root = NSHostingView(rootView: ChatView().environmentObject(d)
            .frame(width: 670, height: 615).background(Color(nsColor: .textBackgroundColor)).tint(.brass))
        window.contentView = root
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        root.layoutSubtreeIfNeeded()
        let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
        root.cacheDisplay(in: root.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name + ".png"))
    }

    static func retryChecks(_ d: Workspace) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = Int(env["RETRY_PORT"] ?? ""), let reply = env["RETRY_ANSWER"] else {
            throw ChatFailure("Run with Tests/check-chat-recovery.sh")
        }
        let originalPort = d.port
        d.port = port
        d.key = "fixture"
        d.servingName = "fixture"
        defer { d.port = originalPort; d.key = ""; d.servingName = ""; d.newChat() }
        for (index, question) in ["Where is the park?", "How long is the trail?", "Is there a delay?"].enumerated() {
            d.newChat()
            d.turns = [Turn(role: "user", text: "What can I see in town?"), Turn(role: "assistant", text: reply)]
            d.prompt = question
            d.send()
            if index == 2 {
                try await wait(d) { d.turns.last?.firstAttempt != nil }
                try await Task.sleep(for: .milliseconds(200))
                d.cancelReply()
            }
            try await wait(d) { !d.chatBusy }
            guard let chat = d.current else { throw ChatFailure("unsaved retry") }
            d.openChat(chat)
            try check(d.turns.count == 4 && d.turns[2].text == question, "one pair only, original prompt saved")
            try check(d.turns.last?.firstAttempt == (index == 2 ? nil : reply), "saved first reply or restored after cancel")
            try check(d.turns.last?.text == (index == 0 ? "The park is across the river." : reply), "retry response")
            try check(d.sameAnswerAgain == (index != 0), "duplicate warning after one attempt")
            if index == 0 { try await snapshot(d, "Retry") }
        }
        print("PASS retry, still duplicated, cancellation and reopen")
    }

    static func run() async throws {
        _ = NSApplication.shared
        let d = Workspace(historyFolder: dir.appendingPathComponent("History"))
        d.isolatedHome = dir
        defer { d.stop() }
        guard let model = d.models.first(where: { $0.key == "mlx-community--Qwen3-0.6B-4bit" }) else {
            throw ChatFailure("Missing Qwen3 starter")
        }
        d.selected = model.id
        d.page = .chat
        d.showHistory = false
        d.port = Int.random(in: 49152...61000)
        d.limit = 128
        d.addProject("Sample")
        let project = d.draftProject
        let file = ChatAttachment(kind: .document, name: "Note", text: "My note")
        let prompt = "Name the capital of France in one word."
        d.turns = [Turn(role: "user", text: "Earlier"), Turn(role: "assistant", text: "Fine."),
                   Turn(role: "user", text: prompt, files: [file]), Turn(role: "assistant", text: "")]
        d.streaming = true
        var stopped = false
        for _ in 0..<20 where !stopped { stopped = !d.appendReply("002DUL") }
        try check(stopped && !d.appendReply("late piece") && d.turns.last?.text.count == 36, "stop in stream")
        d.endReply(restoreEmpty: false)
        try check(d.turns.last?.stoppedLoop == true && d.studio.failedRuns.isEmpty &&
                  d.promptTurns.map(\.text) == ["Earlier", "Fine."], "keep only complete pairs")
        guard let chat = d.current else { throw ChatFailure("Lost transcript") }
        d.openChat(chat)
        try check(d.turns.last?.repeating == true && d.promptTurns.count == 2, "reopen")
        try await snapshot(d, "Stopped")
        d.openFreshDraft()
        try check(d.draftProject == project && d.prompt == prompt && d.filesToSend.first?.id == file.id &&
                  d.turns.isEmpty && !d.chatBusy, "safe retry")
        print("PASS stop streamed loop, reopen, retry with files and project without resending")

        d.newChat()
        let photo = ChatAttachment(kind: .image, name: "Picture", data: [Data([10])])
        d.turns = [Turn(role: "user", text: "Read this", files: [photo]), Turn(role: "assistant", text: "")]
        d.job = .media
        d.streaming = true
        let sentence = String(repeating: "A longer answer with a lot of words. ", count: 4) + "Fin."
        for _ in 0..<3 { d.receive(#"{"event":"piece","text":"\#(sentence)"}"#) }
        d.endReply(restoreEmpty: false)
        d.job = nil
        try check(d.turns.last?.stoppedLoop == true && !d.hasMedia, "media loop")
        d.turns.append(Turn(role: "user", text: "Next", files: [file]))
        try check(d.promptTurns.count == 1 && d.promptTurns.first?.files.first?.id == file.id, "file alignment")
        let reply = "This is the exact complete answer I gave to a different question."
        d.turns = [Turn(role: "user", text: "First"), Turn(role: "assistant", text: reply),
                   Turn(role: "user", text: "First"), Turn(role: "assistant", text: reply)]
        try check(!d.sameAnswerAgain, "same question")
        d.turns[2].text = "Second"
        try check(d.sameAnswerAgain && d.promptTurns.count == 4, "offer a fresh draft for identical complete replies")
        let continued = ChatPrompt(d.turns + [Turn(role: "user", text: "Next topic")])
        try check(continued.turns.map(\.text) == ["First", reply, "Next topic"], "duplicate leaves history only")
        var repeated = d.turns
        repeated[0].text = "OK"
        repeated[2].text = "OK"
        try check(ChatContinuity.copiedLastAnswer(repeated), "identical acknowledgments with long answers")
        repeated[2].text = "Repeat that verbatim"
        try check(ChatContinuity.retry(repeated) == nil, "intentional copies")
        repeated[2].text = "Show me something else"
        repeated[3].offeredConnections = ["Test connector"]
        try check(ChatContinuity.retry(repeated) == nil, "never replay tools")
        try check(!ChatContinuity.copied(reply + " $100", previous: reply + " $200"), "changed number")
        try check(!ChatContinuity.copied(reply + " $100", previous: reply + " £100"), "changed currency")
        try check(ChatContinuity.copied("**" + reply + "**", previous: reply), "format-only copy")
        let offer = [Turn(role: "user", text: "When does it close?"),
                     Turn(role: "assistant", text: "At four. Would you like to know when it opens?"),
                     Turn(role: "user", text: "OK")]
        try check(ChatPrompt(offer).turns.map(\.text) == offer.map(\.text), "keep a pending question")
        try check(!ChatContinuity.acknowledgment("ok?") && !ChatContinuity.acknowledgment("OK, explain"),
                  "questions and requests are not acknowledgments")
        try await snapshot(d, "Repeated")
        d.prompt = "Keep my draft"
        d.openFreshDraft()
        try check(d.turns.count == 4 && d.prompt == "Keep my draft", "do not replace a draft")
        d.prompt = ""
        d.openFreshDraft()
        try check(d.turns.isEmpty && d.prompt == "Second", "fresh question")
        d.turns = ["First", "Second", "Third"].flatMap { [Turn(role: "user", text: $0), Turn(role: "assistant", text: "Yes.")] }
        try check(d.sameAnswerAgain, "short repeated replies")
        d.turns.removeLast(2)
        try check(!d.sameAnswerAgain, "short matching answers are common")
        print("PASS media, file alignment, long paragraphs, repeated complete replies and draft protection")

        try await retryChecks(d)
        d.newChat()
        if let path = CommandLine.arguments.dropFirst().first {
            d.adapter = path
            d.prompt = prompt
            d.send()
            try await wait(d) { d.idle && !d.chatBusy }
            try check(d.turns.isEmpty && !d.online && d.studio.failedRuns.contains(path) && d.prompt == prompt,
                      "blocked before server ready or draft submission")
            try await snapshot(d, "Blocked")
            d.retryWithOriginal()
            try check(d.adapter.isEmpty && d.prompt == prompt, "restore draft with original")
            print("PASS older looping run rejected before serving, no question sent, original restored")
        }
        for (question, expected) in [(prompt, "paris"), ("What color is a ripe banana?", "yellow")] {
            d.prompt = question
            d.send()
            try await wait(d) { !d.chatBusy && d.turns.last?.role == "assistant" }
            try check(d.turns.last?.text.lowercased().contains(expected) == true && !d.sameAnswerAgain, "original model answer")
        }
        d.stop()
        try await wait(d) { d.idle }
        print("PASS original on two different questions in the same native Chat")
    }
}
