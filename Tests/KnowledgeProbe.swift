import SwiftUI

/// Synthetic data, a temporary project and a separate local model process.
@main @MainActor
struct KnowledgeProbe {
    static let root = Bundle.main.bundleURL

    static func check(_ success: Bool, _ label: String) throws {
        guard success else { throw ChatFailure(label) }
    }

    static func wait(_ d: Workspace, _ done: () -> Bool) async throws {
        for _ in 0..<2400 {
            if let problem = d.problem { throw ChatFailure(problem) }
            if done() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ChatFailure("Worker timeout")
    }

    static func question(_ d: Workspace, _ text: String) async throws -> Turn {
        let count = d.turns.count
        d.prompt = text
        try check(d.canSend, "Cannot send")
        d.send()
        try await wait(d) { !d.chatBusy && d.turns.count == count + 2 }
        let reply = d.turns.last!
        print(text, "→", reply.text.prefix(380))
        try check(!reply.repeating && reply.documentReply?.isExcerpt == false, "Repeated or ungrounded reply")
        return reply
    }

    static func snapshot<V: View>(_ view: V, _ name: String) async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 810, height: 760),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: view.frame(width: 810, height: 760)
            .background(Color(nsColor: .textBackgroundColor)).tint(.brass))
        window.contentView = host
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent(name + ".png"))
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error.localizedDescription); exit(1) }
    }

    static func run() async throws {
        _ = NSApplication.shared
        let history = root.appendingPathComponent("Fixture")
        let d = Workspace(historyFolder: history)
        d.isolatedHome = root
        defer { d.stop() }
        let source = Workspace.root.appendingPathComponent("Search-1")
        try FileManager.default.createSymbolicLink(at: history.appendingPathComponent("Search-1"), withDestinationURL: source)
        try check(d.knowledge.ready, "Open Knowledge and set up search first.")
        d.addProject("Service desk")
        let project = d.projects.first!
        let worker = d.knowledge
        let created = try await worker.run(.init(op: "create", name: "Staff handbook"))
        let group = created.collections!.first!
        _ = try await worker.run(.init(op: "link", collection: group.id, project: project.id))
        var file = ChatAttachment(kind: .document, name: "Handbook.pdf",
            text: "Office hours are 9 to 5.\u{c}Visitors park behind the north entrance. Parking for visitors is free.",
            pdf: PDFReport(pages: 2, scans: 1, uncertain: [2]))
        do { _ = try KnowledgeWorker.Source(file); throw ChatFailure("Unchecked scan accepted") }
        catch let failure as ChatFailure where failure.localizedDescription.contains("Check the file") {}
        file.pdf = try file.pdf!.checked(file.text, limit: 240_000)
        let second = ChatAttachment(kind: .document, name: "Returns.txt", text: "Send purchases back within thirty days for a refund.")
        _ = try await worker.add([file, second], to: group.id)
        await d.refreshCollections()
        d.newChat(in: project.id)
        try check(d.selectedCollection?.files.count == 2, "Project scope")
        let saved = d.selectedCollection!.files.first!
        var user = APIUser(name: "Team")
        user.knowledge = [group.id]
        _ = try user.issue()
        try d.commitTools { $0.users.append(user) }
        try check(try d.toolSettings.read().users.first?.knowledge == [group.id], "API permissions")
        try await snapshot(KnowledgeView().environmentObject(d), "library")
        try await snapshot(UserEditor(user: user).environmentObject(d), "permissions")
        let long = ChatAttachment(kind: .document, name: "Guide.txt", text: String(repeating: "Apples grow in orchards.\n", count: 260) + "\n" + file.text)
        let evidence = try await d.retriever.retrieve(files: [long], query: "Where can visitors park?", task: .question, budget: 3400)
        try check(evidence.method == .ranked && evidence.passages.contains { $0.text(in: long)?.contains("north") == true }, "Temporary search")
        print("PASS review, add, link, scope, grants and temporary search")

        guard let model = d.models.first(where: { $0.key == "mlx-community--Qwen3-0.6B-4bit" }) else {
            throw ChatFailure("Qwen3-0.6B-4bit is needed for the live chat check.")
        }
        d.selected = model.id
        try check(d.selectedCollection?.id == group.id, "Lost collection when switching models")
        d.port = Int.random(in: 49152...61000)
        d.page = .chat
        d.showHistory = false
        let first = try await question(d, "Where can visitors park?")
        try check(first.documentReply?.matches?.first?.page == 2 && first.text.lowercased().contains("north"), "First answer")
        let current = d.current!
        d.newChat()
        d.openChat(current)
        try check(d.selectedCollection?.id == group.id && d.turns.last?.documentReply?.matches?.first?.page == 2, "Reopen chat")
        let reply = try await question(d, "How much does it cost?")
        try check(reply.text.lowercased().contains("free") && reply.text != first.text &&
                  !reply.text.lowercased().contains("not specified") && reply.text.count < 220, "Parking cost follow-up")
        try await snapshot(ChatView().environmentObject(d), "chat")
        d.collectionChoice = ""
        try check(d.selectedCollection == nil && d.chatInputTurns.isEmpty, "Knowledge leaked after switching off")
        try check(ChatPrompt.priorTopic(in: d.turns, collection: "other", question: "What about it?") == nil, "Cross-collection topic")
        let notice = ChatAttachment(kind: .document, name: "Statement.pdf", text: """
            ALDER COUNTY PUBLIC OFFICE
            2026 Property Tax Notice
            Issued on July 02, 2026
            Map ID A-12345
            Property: 76 Oak Hill Road
            Owner: Alex Example
            Description: Residential
            Tax assessed $1,874.36
            Paid $580.00
            Balance due $1,294.36
            Due date: September 15, 2026
            Pay in person at the main office or mail this slip with payment.
            """, pdf: PDFReport(pages: 1))
        let extra = try await worker.run(.init(op: "create", name: "Statements"))
        let bills = extra.collections!.first { $0.name == "Statements" }!
        _ = try await worker.add([notice], to: bills.id)
        await d.refreshCollections()
        d.newChat()
        d.collectionChoice = bills.id
        let overview = try await question(d, "what is this doc about")
        try check(overview.documentReply?.task == .overview && overview.documentReply?.method == .full,
                  "Single-file overview should read the full notice")
        let expanded = try await question(d, "tell me more about it")
        try check(expanded.documentReply?.task == .details && expanded.text != overview.text &&
                  expanded.text.contains("1,294.36"), "Follow-up should give concrete details from the notice")
        let clarify = try await question(d, "?")
        try check(clarify.text.hasSuffix("?") && clarify.documentReply?.matches == nil, "Ambiguous prompt generated facts")
        let amount = try await question(d, "how much is it")
        try check(amount.text.contains("1,294.36") && amount.text.count < 130 && !amount.text.contains("580.00"), "Buried balance")
        let due = try await question(d, "when is it due?")
        try check(due.text.contains("September 15") && !due.text.contains("1,294.36"), "Date follow-up")
        _ = try await question(d, "?")
        try check(ChatPrompt.priorTopic(in: d.turns, collection: bills.id, question: "Try again") == "when is it due?",
                  "Clarification replaced the substantive question")
        let again = try await question(d, "what is this doc about")
        try check(again.documentReply?.method == .full, "Earlier fact narrowed a new overview")
        _ = try await worker.run(.init(op: "delete", collection: bills.id))
        print("PASS summary to amount to date")
        d.stop()
        try await wait(d) { !d.online }
        print("PASS live chat, saved page, follow-up and scope isolation")
        d.copyToTraining(saved, collection: group.id)
        try await wait(d) { !d.knowledgeBusy }
        try check(d.studio.material.files.first?.text == file.text && d.page == .train, "Training copy")
        let result = try await worker.run(.init(op: "remove", collection: group.id, file: saved.id))
        try check(result.collections?.first?.files.count == 1, "Removal")
        let deleted = try await worker.run(.init(op: "delete", collection: group.id))
        try check(deleted.collections?.isEmpty == true && d.studio.material.files.first?.text == file.text, "Independent copies")
        let reopened = Workspace(historyFolder: history)
        reopened.openChat(current)
        try check(reopened.turns.last?.documentReply?.matches?.first?.page == 2, "Saved citation after removal")
        print("PASS training copy, file removal, collection deletion and archived evidence")
    }
}
