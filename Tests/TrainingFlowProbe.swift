import SwiftUI

@main @MainActor
struct TrainingFlowProbe {
    static let dir = Bundle.main.bundleURL

    static func check(_ condition: Bool, _ label: String) throws {
        if !condition { throw ChatFailure(label) }
    }

    static func wait(_ d: Workspace, until done: () -> Bool) async throws {
        for _ in 0..<3000 {
            if let problem = d.problem { throw ChatFailure(problem) }
            if done() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw ChatFailure("Timeout · \(d.status) · \(d.studio.message)")
    }

    static func capture(_ d: Workspace, _ name: String, _ width: CGFloat = 880, _ height: CGFloat = 740, preview: TrainingSource? = nil) async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let root = NSHostingView(rootView: Group {
            if let preview, name == "CheckText", let report = preview.pdf {
                PDFReview(name: preview.name, text: preview.text, report: report) { _ in }
            } else if let preview { DocumentPreview(name: preview.name, text: preview.text, pdf: preview.pdf) }
            else { TrainingView().environmentObject(d) }
        }
            .frame(width: width, height: height).background(Color(nsColor: .textBackgroundColor)).tint(.brass))
        window.contentView = root
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        root.layoutSubtreeIfNeeded()
        let pixels = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
        root.cacheDisplay(in: root.bounds, to: pixels)
        try pixels.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name + ".png"))
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL \(error.localizedDescription)"); exit(1) }
    }

    static func run() async throws {
        _ = NSApplication.shared
        let root = dir.appendingPathComponent("Library/Application Support/MLX Pro")
        let d = Workspace(historyFolder: root)
        defer { d.stop() }
        d.isolatedHome = dir
        guard let qwen = d.models.first(where: { $0.key == "mlx-community--Qwen3-0.6B-4bit" })
        else { throw ChatFailure("Missing Qwen starter") }
        let s = d.studio
        d.selected = qwen.id
        d.port = Int.random(in: 49152...61000)
        d.page = .train
        try check(s.loadError == nil && s.current.examples.isEmpty && d.idle, "fresh private storage")
        try await capture(d, "Start", 690, 645)
        try await documentChecks(d, root: root)
        try s.name("Project Apricot", new: false)
        let file = dir.appendingPathComponent("Project guide.txt")
        let source = "The project name is Apricot. Alan will deliver the first report on June 10."
        try source.write(to: file, atomically: true, encoding: .utf8)
        await s.read([file])
        try check(s.material.files.count == 1 && s.material.files[0].text == source, "file import")
        s.material.notes = "Our support team answers calls on weekdays. On Saturday, please email the team."
        d.start()
        try await wait(d) { d.online }
        let session = d.key
        d.prompt = "Keep this unsent message."
        try await capture(d, "Add")
        s.draft(using: d)
        try check(s.drafting && !d.canSend, "drafting locks chat")
        try await wait(d) { !s.drafting }
        try check(d.key == session && d.activeChat == nil && d.turns.isEmpty && d.prompt == "Keep this unsent message.",
                  "reuse running model without touching chat")
        try check(s.stage == .review && s.approved == 0 && !s.current.examples.isEmpty, "drafts only · \(s.message)")
        try check(s.current.examples.allSatisfy { !$0.answer.isEmpty && $0.excerpt == $0.answer } &&
                  s.current.examples.contains(where: { $0.sourceName == file.lastPathComponent && $0.fileID == s.material.files.first?.id }), "exact source answers")
        let restored = TrainingStudio(root: root)
        try check(restored.current == s.current && restored.material.sources.isEmpty, "sets survive reopening, raw notes do not")
        print("PASS local drafting from a file and notes, no chat mutation, saved \(s.pending) unapproved questions")
        var example = s.current.examples.first(where: { $0.sourceName == file.lastPathComponent })!
        example.approved = true
        try s.put(example)
        example.question = "What is the project called?"
        example.answer = "The project is called Apricot."
        try s.put(example)
        try check(s.approved == 0, "edited answer must be reviewed")
        example.approved = true
        try s.put(example)
        for question in ["What is the name of the project?", "What did we name our project?", "Which name did we pick for our project?"] {
            try s.put(TrainingExample(question: question, answer: "The name of the project is Apricot.", sourceName: "Written by you", approved: true))
        }
        try s.put(TrainingExample(question: "Leave this out?", answer: "EXCLUDED", sourceName: "Manual"))
        try s.put(TrainingExample(question: "What name did we give the project?", answer: "The name of the project is Apricot.",
                                  sourceName: "Written by you", checkOnly: true))
        try await capture(d, "Review", 880, 810)
        s.go(.train)
        d.trainingDefaults()
        try check(d.steps == 16 && d.layers == 4 && d.learningRate == 0.00001, "small set defaults")
        d.train()
        try check(d.job == .local && d.key == session, "training must not shut down an active server")
        try await capture(d, "Busy")
        d.stop()
        try await wait(d) { d.idle }
        try await capture(d, "Train", 740, 680)
        d.train()
        try check(d.job == .training, "start training")
        let snapshots = root.appendingPathComponent("Training Runs")
        let jsonl = String(decoding: try s.store.trainingData(s.current), as: UTF8.self)
        try check(!jsonl.contains("EXCLUDED") && !jsonl.contains("What name did we give") && !jsonl.contains("June 10") && jsonl.contains("Apricot") &&
                  jsonl.split(separator: "\n").count == 4, "approved-only training")
        try await wait(d) { d.idle }
        guard let version = s.result else { throw ChatFailure("Missing saved version") }
        let reopened = TrainingStudio(root: root)
        try check(reopened.versionTitle(version) == "Project Apricot · Run 1", "friendly run name survives relaunch")
        let metadata = try String(contentsOf: version.appendingPathComponent("mlx-pro.json"), encoding: .utf8)
        try check(!metadata.contains("Apricot"), "set name kept out of shared model metadata")
        try check(d.completed?.path == version.path && d.loss.count == 16 && s.lastCount == 4 &&
                  d.adaptersForModel(qwen.id).contains(version) && s.stage == .test &&
                  Workspace.files(snapshots).isEmpty && d.prompt == "Keep this unsent message.", "training result and cleanup")
        let report = RunQuality.load(version)
        try check(report?.validationExamples == 1 && report?.replyChecks == 4 && report?.replyCheckVersion == 2 &&
                  (report?.originalLoss ?? 0) > (report?.selectedLoss ?? 100), "validated saved checkpoint")
        s.question = "What is the project name?"
        d.compare(version)
        try check(d.job == .compare, "start comparison")
        try await wait(d) { d.idle }
        try check(!s.comparison.original.isEmpty && !s.comparison.trained.isEmpty &&
                  d.prompt == "Keep this unsent message." && d.adapter.isEmpty && d.history.isEmpty, "independent comparison")
        try await capture(d, "Try", 880, 820)
        print("PASS real QLoRA, four approved pairs, one validation pair, sixteen steps, before/after comparison, unsent message preserved")
        print("Held-out test contains Apricot · original \(s.comparison.original.contains("Apricot")), trained \(s.comparison.trained.contains("Apricot"))")
        d.prompt = ""
        d.useTrainedVersion(version)
        try check(d.page == .chat && d.adapter == version.path, "use in Chat")
        d.prompt = "What is the project called?"
        d.limit = 64
        d.send()
        try await wait(d) { !d.chatBusy && d.turns.count >= 2 }
        let answer = d.turns.last!
        try check(!answer.text.isEmpty && d.history.count == 1, "trained version answers in Chat")
        d.teach(answer)
        try check(d.page == .train && s.editor?.question == d.turns[0].text &&
                  s.editor?.answer == answer.text && s.editor?.approved == false, "single chat exchange to editable draft")
        s.editor = nil
        s.go(.add)
        let before = s.current
        s.draft(using: d)
        s.cancelDrafting()
        try await Task.sleep(for: .milliseconds(300))
        try check(before == s.current && !s.busy && d.online, "cancellation leaves server and set alone")
        d.stop()
        try await wait(d) { d.idle }
        let loop = "ULOB" + String(repeating: "002DUL", count: 30)
        d.turns += [Turn(role: "user", text: "Sample"), Turn(role: "assistant", text: loop)]
        d.saveConversation()
        guard let broken = d.current else { throw ChatFailure("Missing test chat") }
        d.newChat()
        d.openChat(broken)
        try check(s.failedRuns.contains(version.path) && d.turns.last?.repeating == true, "detect a loop in old history")
        d.prompt = "Keep my question"
        d.send()
        try check(d.idle && d.problem != nil, "do not start a broken add-on")
        d.problem = nil
        d.retryWithOriginal()
        try check(d.adapter.isEmpty && d.turns.isEmpty && d.prompt == "Keep my question" &&
                  d.history.contains { $0.id == broken.id }, "return to original and preserve draft and history")
        s.failedRuns.removeAll()
        s.receiveComparison(["version": "trained", "answer": loop, "reason": "loop"])
        d.useTrainedVersion(version)
        try check(d.adapter.isEmpty && s.failedRuns.contains(version.path), "failed comparison blocks Chat handoff")
        d.useExample()
        try check(s.input == .sample && d.steps == 5 && d.dataFolder == nil, "sample path")
        let sample = try s.prepareTraining(folder: nil, model: qwen)
        try check(sample.path == "-" && sample.data?.split(separator: 10).count == 4, "bundled sample data")
        try s.removeCurrent()
        try check(s.versionTitle(version) == version.lastPathComponent && FileManager.default.fileExists(atPath: version.path),
                  "deleting a set removes the private label but keeps the add-on")
        guard let run = d.savedAddOns.first(where: { $0.id == version.path }),
              run.url.deletingLastPathComponent().path == root.appendingPathComponent("Adapters").path else {
            throw ChatFailure("Missing isolated training output")
        }
        try d.removeAddOn(run) { url in
            try FileManager.default.moveItem(at: url, to: dir.appendingPathComponent("Test Trash"))
        }
        try check(d.savedAddOns.isEmpty && d.matchingAdapters.isEmpty && d.completed == nil &&
                  FileManager.default.fileExists(atPath: qwen.id), "removing the last run leaves the original installed")
        print("PASS removal of a real trained add-on after deleting its set")
        print("PASS use in Chat, teach from reply, cancellation and sample")
    }

    static func documentChecks(_ d: Workspace, root: URL) async throws {
        let s = d.studio
        let url = dir.appendingPathComponent("Report.pdf")
        PDFReaderTests.make(url)
        d.attach([url])
        try await wait(d) { !d.importing }
        guard let chat = d.filesToSend.first else { throw ChatFailure("Failed to read scan in Chat") }
        try check(chat.pdf?.empty == [4] && chat.readableText.contains("[Page 2]") &&
                  chat.readableText.contains("blue bicycle"), "PDF in Chat")
        let fromDisk = try JSONDecoder().decode(ChatAttachment.self, from: JSONEncoder().encode(chat))
        try check(fromDisk.readableText == chat.readableText && fromDisk.data.isEmpty, "PDF history stores text, no images")
        d.filesToSend[0].pdf?.uncertain = [2]
        try check(d.needsPDFReview && !d.canSend, "chat blocks an unchecked scan")
        let corrected = chat.text.replacingOccurrences(of: "blue bicycle", with: "green bicycle")
        try d.reviewPDF(chat.id, text: corrected)
        try check(!d.needsPDFReview && d.filesToSend[0].text.contains("green bicycle") &&
                  fromDisk.text.contains("blue bicycle"), "edit a draft without changing the saved copy")
        d.filesToSend = []
        try s.name("Reading test", new: false)
        await s.read([url])
        guard let source = s.material.files.first else { throw ChatFailure("No file in Training") }
        try check(source.text == chat.text && source.pieces.contains { $0.page == 2 && $0.text.contains("blue bicycle") },
                  "shared reader and PDF page provenance")
        if #available(macOS 26, *) {
            try check(source.pieces.contains { $0.page == 3 && $0.text.contains("| Denver | 17 |") }, "table retained for drafts")
            let hits = SourceHit.search("What is the count for Denver?", sources: [source])
            try check(hits.first?.page == 3 && hits.first!.text.contains("Count") &&
                      hits.first!.text.contains("| Denver | 17 |"), "find facts with page and heading")
            try check(SourceHit.search("UnrelatedWord", sources: [source]).isEmpty, "no invented results")
        }
        try await capture(d, "Scans", 820, 870)
        s.material.files[0].pdf?.uncertain = [2]
        s.draft(using: d)
        try check(!s.drafting && s.message.contains("Check Text"), "training blocks unchecked scans")
        try await capture(d, "CheckText", 890, 620, preview: s.material.files[0])
        try s.reviewPDF(source.id, text: corrected)
        try check(s.material.files[0].pieces.contains { $0.page == 2 && $0.text.contains("green bicycle") },
                  "training reads the checked text on its original page")
        let tablePage = source.text.components(separatedBy: "\u{c}")[2]
        let tablePreview = TrainingSource(name: "Supply list.pdf", text: tablePage, pdf: PDFReport(pages: 1, scans: 1, tables: 1))
        try await capture(d, "Table", 610, 490, preview: tablePreview)
        let second = TrainingSource(name: source.name, text: "This other document has the same name.")
        s.material.files.append(second)
        try s.put(TrainingExample(question: "Which bicycle?", answer: "Blue", sourceName: source.name,
                                  excerpt: "Blue bicycle", approved: true, fileID: source.id, pageNumber: 2))
        try s.put(TrainingExample(question: "Which city?", answer: "Denver", sourceName: source.name,
                                  excerpt: "Denver", fileID: source.id, pageNumber: 3))
        try s.put(TrainingExample(question: "Which code?", answer: "Keep this", sourceName: second.name,
                                  approved: true, fileID: second.id))
        try s.put(TrainingExample(question: "Where?", answer: "Another answer", sourceName: "Written by you", approved: true))
        try s.put(TrainingExample(question: "Old?", answer: "Old source", sourceName: "Report.pdf", excerpt: "Old source"))
        try check(s.filesInSet.count == 3 && s.filesInSet[0].approved == 1 && s.filesInSet[0].examples.count == 2, "linked drafts and approvals")
        try await capture(d, "Removal", 800, 750)
        try s.removeFile(s.filesInSet[0])
        try check(s.material.files.map(\.id) == [second.id] && s.current.examples.count == 3, "same-name files stay separate")
        let saved = TrainingStudio(root: root)
        let export = String(decoding: try saved.store.trainingData(saved.current), as: UTF8.self)
        try check(!export.contains("Blue") && !export.contains("Denver") && export.contains("Keep this") &&
                  export.contains("Another answer") && FileManager.default.fileExists(atPath: url.path),
                  "removed file stays out of training and export, original preserved")
        try check(saved.filesInSet.count == 2 && saved.filesInSet.last?.older == true, "identify older sources")
        try saved.removeFile(saved.filesInSet[0])
        try check(TrainingStudio(root: root).current.approved.count == 1, "remove from reopened set")
        try saved.removeFile(saved.filesInSet[0])
        try check(saved.current.examples.count == 1 && saved.filesInSet.isEmpty, "legacy removal leaves manual pair")
        try s.removeCurrent()
        await s.read([url])
        try s.removeFile(s.filesInSet[0])
        try check(s.material.files.isEmpty && s.current.examples.isEmpty, "remove before drafting")
        if #available(macOS 26, *) {
            s.material.files = [tablePreview]
            s.draft(using: d)
            try await wait(d) { !s.drafting }
            try check(s.current.examples.contains { $0.fileID == tablePreview.id && $0.pageNumber == 1 &&
                $0.answer.contains("| Color | Location | Count |") && !$0.approved }, "draft with real table header and source ID")
            print("PASS real Qwen drafts from the scanned table with the source page and column names")
            d.stop()
            try await wait(d) { d.idle }
            try s.removeCurrent()
        }
        print("PASS scanned PDF in Chat and Training, page references, removal before drafting, after approval and on reopen")
    }
}
