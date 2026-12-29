import SwiftUI

@main @MainActor
struct AddOnRemovalProbe {
    static let dir = Bundle.main.bundleURL
    static let fm = FileManager.default

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw ChatFailure(message) }
    }

    static func reject(_ action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw ChatFailure("Unsafe removal was allowed")
    }

    static func capture(_ d: Workspace) async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let view = NSHostingView(rootView: TrainedModels().environmentObject(d)
            .padding(20).frame(width: 640, height: 360, alignment: .top).background(Color(nsColor: .textBackgroundColor)).tint(.brass))
        window.contentView = view
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        view.layoutSubtreeIfNeeded()
        let pixels = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: pixels)
        try pixels.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("Runs.png"))
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL \(error.localizedDescription)"); exit(1) }
    }

    static func run() async throws {
        _ = NSApplication.shared
        let root = dir.appendingPathComponent("Private")
        let base = root.appendingPathComponent("Models/Test--Qwen3-0.6B-4bit")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try Data(#"{"model_type":"qwen3","quantization":{"bits":4}}"#.utf8).write(to: base.appendingPathComponent("config.json"))
        try Data([9]).write(to: base.appendingPathComponent("model.safetensors"))
        guard let model = Model(base) else { throw ChatFailure("Missing fixture") }
        let d = Workspace(historyFolder: root)
        let s = d.studio
        d.models = [model]
        d.selected = model.id
        try s.name("Help desk", new: false)
        try s.put(TrainingExample(question: "How do I get help?", answer: "Call us.", sourceName: "Written by you", approved: true))
        let folder = root.appendingPathComponent("Adapters")
        let info = try JSONSerialization.data(withJSONObject: ["base": model.id])
        func make(_ url: URL, legacy: Bool = false) throws {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(count: 2_000_000).write(to: url.appendingPathComponent("adapters.safetensors"))
            try Data("{}".utf8).write(to: url.appendingPathComponent("adapter_config.json"))
            try info.write(to: url.appendingPathComponent(legacy ? "brasswing.json" : "mlx-pro.json"))
        }
        var urls = [URL]()
        for index in 1...3 {
            let url = folder.appendingPathComponent("2026-12-01 11.00 · 0000000\(index)")
            try make(url, legacy: index == 1)
            s.trained(path: url.path, count: 1)
            urls.append(url)
        }
        let outside = dir.appendingPathComponent("Other")
        try make(outside)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: outside)
        try reject { _ = try SavedAddOn(outside, root: root) }
        d.reloadAdapters()
        try check(d.matchingAdapters.map(\.path) == urls.reversed().map(\.path), "legacy included and symlink ignored")
        let target = d.savedAddOns[1]
        let originalSet = s.current
        d.adapter = target.id
        s.result = target.url
        s.comparison = .init(question: "A sample question")
        s.failedRuns.insert(target.id)
        d.completed = target.url
        d.loss = [.init(id: 1, loss: 2)]
        d.validation = 3
        d.addProject("Support")
        guard let project = d.draftProject else { throw ChatFailure("Missing project") }
        d.turns = [Turn(role: "user", text: "Help"), Turn(role: "assistant", text: "Please call.")]
        d.saveConversation()
        guard let chat = d.current else { throw ChatFailure("Missing chat") }
        d.prompt = "Unsent"
        let file = ChatAttachment(kind: .document, name: "Note", text: "A note")
        d.filesToSend = [file]
        try await capture(d)

        func refuse(_ addOn: SavedAddOn) throws {
            try reject { try d.removeAddOn(addOn) { _ in fatalError("Should never reach Trash") } }
        }
        for job in [TaskKind.local, .training, .compare] {
            d.job = job
            try refuse(target)
        }
        d.job = nil
        d.streaming = true
        try refuse(target)
        d.streaming = false
        d.saveFailed = true
        try refuse(target)
        d.saveFailed = false
        var tried = false
        try reject {
            try d.removeAddOn(target) { _ in tried = true; throw ChatFailure("Trash unavailable") }
        }
        try check(tried && d.adapter == target.id && d.activeChat == chat.id && s.comparison.question != ""
                  && d.completed == target.url && d.removedAddOnName == nil && d.savedAddOns.count == 3, "failed move changed state")
        print("PASS in-use, busy and unsaved guards, failed Trash handoff")

        let trash = dir.appendingPathComponent("Test Trash")
        try d.removeAddOn(target) { url in
            try check(url.path == urls[1].path, "wrong folder")
            try fm.moveItem(at: url, to: trash)
        }
        try check(d.adapter.isEmpty && d.activeChat == nil && d.prompt == "Unsent" && d.draftProject == project
                  && d.filesToSend.first?.id == file.id && d.turns.isEmpty, "lost unsent draft")
        try check(d.completed == nil && d.loss.isEmpty && d.validation == nil && s.result == nil
                  && s.comparison.question.isEmpty && s.failedRuns.isEmpty && s.current == originalSet, "stale training state")
        try check(d.removedAddOnName == "Help desk · Run 2" && d.matchingAdapters.count == 2
                  && !fm.fileExists(atPath: target.id) && Model(base) != nil, "wrong removal")
        try refuse(target)
        let reopened = Workspace(historyFolder: root)
        reopened.models = [model]
        reopened.selected = model.id
        reopened.openChat(chat)
        try check(reopened.viewOnly && reopened.missingChatAddOn && reopened.turns.last?.text == "Please call."
                  && !reopened.canSend && reopened.studio.current == originalSet, "chat or examples not preserved")
        try check(reopened.matchingAdapters.map(reopened.studio.versionTitle) == ["Help desk · Run 3", "Help desk · Run 1"], "renumbered")
        try fm.moveItem(at: trash, to: urls[1])
        reopened.reloadAdapters()
        reopened.openChat(chat)
        try check(!reopened.viewOnly && reopened.adapter == target.id && reopened.matchingAdapters.count == 3, "restore")
        print("PASS middle run, stable labels, draft, files, project, history, examples, restart and restore")

        reopened.job = .local
        let other = reopened.savedAddOns[0]
        try reopened.removeAddOn(other) { try fm.moveItem(at: $0, to: trash) }
        try check(reopened.job == .local && reopened.adapter == target.id && reopened.current?.id == chat.id
                  && !reopened.viewOnly && reopened.turns.last?.text == "Please call.", "disturbed an unrelated server or chat")
        try fm.moveItem(at: trash, to: other.url)
        print("PASS removing an unused run leaves the active server and chat alone")

        let old = d.savedAddOns[0]
        try fm.moveItem(at: old.url, to: dir.appendingPathComponent("Moved"))
        try make(old.url)
        try refuse(old)
        let extra = old.url.appendingPathComponent("keep.txt")
        try Data([1]).write(to: extra)
        d.reloadAdapters()
        try refuse(d.savedAddOns[0])
        try check(fm.fileExists(atPath: extra.path), "unrelated file lost")
        let legacy = d.savedAddOns.last!
        try fm.createSymbolicLink(at: legacy.url.appendingPathComponent("0000001_adapters.safetensors"),
                                  withDestinationURL: base.appendingPathComponent("model.safetensors"))
        d.reloadAdapters()
        try refuse(d.savedAddOns.last!)
        print("PASS replaced folders, symlinks, extra files and paths outside Adapters rejected")
    }
}
