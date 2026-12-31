import SwiftUI

@main @MainActor
struct ChatLibraryProbe {
    static var dir: URL { Bundle.main.bundleURL }
    static func require(_ ok: Bool, _ message: String) throws {
        if !ok { throw ChatFailure("Test failed. \(message)") }
    }

    static func wait(_ d: Workspace, _ condition: () -> Bool) async throws {
        for _ in 0..<3000 {
            if let issue = d.problem { throw ChatFailure(issue) }
            if condition() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw ChatFailure("Test timeout")
    }

    static func ask(_ d: Workspace, _ prompt: String, with files: [String] = []) async throws -> String {
        let count = d.turns.count
        d.attach(files.map { dir.appendingPathComponent($0) })
        try await wait(d) { !d.importing }
        try require(d.filesToSend.count == files.count, "Attachments were lost")
        d.prompt = prompt
        try require(d.canSend, "Unavailable composer")
        d.send()
        try await wait(d) { d.turns.count == count + 2 && !d.chatBusy }
        try require(d.activeChat != nil && d.turns[count].files.count == files.count, "Save failed")
        let output = d.turns[count + 1].text
        print(d.model!.title, String(output.prefix(160)))
        return output
    }

    static func snapshot<V: View>(_ view: V, name: String, width: CGFloat = 1100, height: CGFloat = 720) async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let root = NSHostingView(rootView: view.frame(width: width, height: height).background(Color(nsColor: .textBackgroundColor)))
        window.contentView = root
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        root.layoutSubtreeIfNeeded()
        guard let pixels = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { throw ChatFailure("Snapshot failed") }
        root.cacheDisplay(in: root.bounds, to: pixels)
        try pixels.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name + ".png"))
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error.localizedDescription); exit(1) }
    }

    static func run() async throws {
        _ = NSApplication.shared
        let models = CommandLine.arguments.dropFirst().compactMap { Model(URL(fileURLWithPath: $0).standardizedFileURL) }
        try require(models.count == 3, "Missing models")
        let folder = dir.appendingPathComponent("history")
        let d = Workspace(historyFolder: folder)
        d.isolatedHome = dir
        defer { d.stop() }
        d.page = .chat
        d.models = models
        d.selected = models[0].id
        try require(models.map { $0.manifest.context } == [32768, 8192, 131072], "Declared model window")
        try require(d.chatWindow == models[0].estimatedWindow && d.chatWindow > 8192, "Selected model window")
        let textFile = ChatAttachment(kind: .document, name: "Long.txt", text: String(repeating: "a", count: 30000))
        try d.validateFiles([textFile])
        d.port = Int.random(in: 49152...61000)
        d.limit = 96
        d.addProject("Research")
        let notes = "Meeting on Tuesday"
        let pdfData = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 260, height: 180)
        let context = CGContext(consumer: CGDataConsumer(data: pdfData)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.textPosition = CGPoint(x: 15, y: 80)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: notes)), context)
        context.endPDFPage()
        context.closePDF()
        try pdfData.write(to: dir.appendingPathComponent("Meeting.pdf"))
        try notes.write(to: dir.appendingPathComponent("Note.md"), atomically: true, encoding: .utf8)
        try #"{\rtf1 Meeting on Tuesday}"#.write(to: dir.appendingPathComponent("Note.rtf"), atomically: true, encoding: .utf8)
        for file in ["Meeting.pdf", "Note.rtf", "Note.md"] {
            let content = try await ChatAttachment.prepare(dir.appendingPathComponent(file), runtime: Workspace.runtime, python: Workspace.python)
            try require(content.text.contains(notes), "Document extraction \(file)")
        }
        print("PASS PDF, RTF and Markdown extraction")
        try require(d.restriction(.image) != nil && d.restriction(.audio) != nil, "Ungated media")
        d.attach([dir.appendingPathComponent("Sample.jpg")])
        try require(d.problem != nil && d.filesToSend.isEmpty, "Drop bypassed gate")
        d.problem = nil
        let answer = try await ask(d, "What is the name of the project?", with: ["Brief.docx"])
        try require(!answer.isEmpty && d.turns[0].content.contains("Apricot"), "Document missing")
        try require(d.loadedWindow == models[0].estimatedWindow && (d.lastPromptTokens ?? 0) > 0, "Loaded context and prompt count")
        try await snapshot(ChatContextDetails().environmentObject(d), name: "Context", width: 360, height: 335)
        let chat = d.history[0]
        try require(chat.project == d.projects[0].id, "Project missing")
        d.stop()
        try await wait(d) { d.idle }
        let reopened = Workspace(historyFolder: folder)
        reopened.models = models
        reopened.selected = models[1].id
        reopened.openChat(reopened.history[0])
        try require(reopened.selected == models[0].id && reopened.turns[1].text == answer &&
                    reopened.turns[0].files[0].text.contains("Apricot"), "History round trip")
        d.addProject("Clips")
        let clips = d.projects.first(where: { $0.name == "Clips" })!
        try require(d.updateHistory { store in
            try store.rename(chat.id, title: "Project brief")
            try store.move(chat.id, to: clips.id)
        }, "Unable to rename and move")
        try require(d.history.first?.project == clips.id && d.history.first?.title == "Project brief", "Move not saved")
        d.removeProject(clips)
        try require(d.history.first?.project == nil, "Removing project deleted its chat")
        print("PASS document, archive, relaunch, model restore, move, rename and project removal")
        d.prompt = "Spell the project name."
        d.switchChatModel(to: models[2].id)
        try require(!d.viewOnly && d.prompt == "Spell the project name." && d.current?.id == chat.id &&
                    d.current?.title == "Project brief" && d.turns.first?.files.count == 1 &&
                    d.lastPromptTokens == nil && d.loadedWindow == nil, "Switch lost state")
        let continued = try await ask(d, "Which project is named in the file?")
        try require(continued.lowercased().contains("apricot") && d.current?.id == chat.id &&
                    d.turns.last?.documentReply?.files(in: d.turns).count == 1, "File lost after switching")
        d.newChat()
        d.openChat(d.history.first { $0.id == chat.id }!)
        try require(d.selected == models[2].id && d.turns.count == 4 && d.turns[1].replyModel == models[0].title &&
                    d.turns[3].replyModel == models[2].title, "Switch not saved")
        d.switchChatModel(to: models[0].id)
        let resumed = try await ask(d, "What is the project called?")
        try require(d.history.count == 1 && d.activeChat == chat.id &&
                    resumed.lowercased().contains("apricot") && !d.turns.last!.repeating, "Return to original model")
        d.stop()
        try await wait(d) { d.idle }
        print("PASS Qwen → Gemma → reopen → Qwen, saved transcript, draft, file, labels and model window")
        d.selected = models[1].id
        try require(d.loadedWindow == nil && d.chatWindow == 8192 && d.lastPromptTokens == nil, "Switch resets context")
        do {
            try d.validateFiles([textFile])
            let tooLong = ChatAttachment(kind: .document, name: "TooLong.txt", text: String(repeating: "b", count: 384001))
            try d.validateFiles([tooLong])
            throw ChatFailure("Exceeded chat import limit")
        } catch let error as ChatFailure where error.localizedDescription.contains("384 KB") {}
        try d.validateFiles([textFile])
        try require(d.restriction(.image) == nil && d.restriction(.video) == nil && d.restriction(.audio) != nil, "Vision gates")
        d.adapter = "test"
        try require(d.restriction(.image) != nil, "Adapter gate")
        d.adapter = ""
        d.mediaInstalled = false
        try require(d.restriction(.image) != nil, "Runtime gate")
        d.mediaInstalled = true
        let picture = try await ask(d, "What is the main color?", with: ["Sample.jpg"])
        try require(picture.lowercased().contains("red"), "Image content")
        d.newChat(in: d.projects[0].id)
        let video = try await ask(d, "What color is in these four video frames?", with: ["Clip.mp4"])
        try require(video.lowercased().contains("red") && d.turns[0].files[0].data.count == 4, "Video input")
        d.selected = models[2].id
        try require(d.chatWindow == models[2].estimatedWindow && d.chatWindow > 8192, "Nested text context")
        let sound = try await ask(d, "Transcribe this speech exactly.", with: ["Voice.aiff"])
        try require(d.chatWindow == 8192 && (d.lastPromptTokens ?? 0) > 0, "Media context and prompt count")
        print("PASS context windows on selection, launch, model switch and media", models.map(\.estimatedWindow))
        try require(sound.lowercased().contains("bicycle") && sound.lowercased().contains("library"), "Audio was not understood")
        let saved = d.history[0]
        d.switchChatModel(to: models[0].id)
        try require(d.problem != nil && d.current?.id == saved.id && d.selected == models[2].id,
                    "Incompatible model accepted a saved audio clip")
        d.problem = nil
        d.newChat()
        d.openChat(saved)
        let next = try await ask(d, "What color was the bicycle? Reply with just the color.")
        try require(next.lowercased().contains("blue") && !next.contains("42") && next != sound, "Audio follow-up")
        d.helpTopic = .files
        try await snapshot(HelpGuide().environmentObject(d), name: "Help", width: 760, height: 550)
        d.limit = 512
        try await snapshot(ChatView().environmentObject(d), name: "Chat", width: 920)
        d.removeChat(saved)
        try require(d.turns.isEmpty && !d.history.contains(where: { $0.id == saved.id }), "Chat removal")
        print("PASS image, video, sound, saved audio follow-up, help, chat UI and deletion")
    }
}
