import SwiftUI
import PDFKit

@main @MainActor
struct DocumentChatProbe {
    static let root = Bundle.main.bundleURL
    static let first = "what is this document about"
    static let second = "so what are the details"

    static func require(_ result: Bool, _ message: String) throws {
        if !result { throw ChatFailure(message) }
    }

    static func scan() throws -> ChatAttachment {
        let frame = PDFReaderTests.page
        let image = CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        image.scaleBy(x: 2, y: 2)
        image.setFillColor(gray: 1, alpha: 1)
        image.fill(frame)
        image.setFillColor(gray: 0, alpha: 1)
        let rows = ["ALDER COUNTY PUBLIC OFFICE", "2026 Property Tax Notice", "Issued on July 02, 2026",
                    "Map ID A-12345", "Property: 76 Oak Hill Road", "Owner: Alex Example", "Description: Residential",
                    "Tax assessed $1,874.36", "Paid $580.00", "Balance due $1,294.36", "Due date: September 15, 2026",
                    "Pay in person at the main office or mail this slip with payment."]
        for (index, row) in rows.enumerated() {
            PDFReaderTests.draw(row, 42, CGFloat(730 - index * 43), on: image)
        }
        let url = root.appendingPathComponent("Alder County.pdf")
        var box = frame
        let pdf = CGContext(url as CFURL, mediaBox: &box, nil)!
        pdf.beginPDFPage(nil)
        pdf.draw(image.makeImage()!, in: frame)
        pdf.endPDFPage()
        pdf.closePDF()
        try require(PDFDocument(url: url)?.page(at: 0)?.string?.isEmpty != false, "Must be an image-only PDF")
        return ChatAttachment(kind: .document, name: url.lastPathComponent)
    }

    static func wait(_ d: Workspace, _ done: () -> Bool) async throws {
        for _ in 0..<2400 {
            if let error = d.problem { throw ChatFailure(error) }
            if done() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ChatFailure("Worker timed out")
    }

    static func ask(_ d: Workspace, _ text: String) async throws -> Turn {
        let count = d.turns.count
        d.prompt = text
        d.send()
        try await wait(d) { !d.chatBusy && d.turns.count == count + 2 }
        guard let answer = d.turns.last else { throw ChatFailure("missing reply") }
        print(d.model!.title, answer.documentReply?.warning ?? "model reply", answer.text.prefix(750))
        try require(d.turns[count].text == text && answer.documentReply != nil && !answer.repeating,
                    "document missing, prompt changed or looping")
        return answer
    }

    static func snapshot(_ d: Workspace, _ name: String) async throws {
        d.showHistory = false
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 820),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let view = NSHostingView(rootView: ChatView().environmentObject(d)
            .frame(width: 760, height: 820).background(Color(nsColor: .textBackgroundColor)).tint(.brass))
        window.contentView = view
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        view.layoutSubtreeIfNeeded()
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent(name + ".png"))
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error.localizedDescription); exit(1) }
    }

    static func run() async throws {
        _ = NSApplication.shared
        let fixture = try scan()
        let file = try await ChatAttachment.prepare(root.appendingPathComponent(fixture.name), runtime: Workspace.runtime, python: Workspace.python)
        try require(file.pdf?.scans == 1 && file.text.contains("1,294.36") && file.text.contains("580.00"), "OCR numbers")
        print("PASS scan\n" + file.text)
        try await cases(file)
        for key in ["Qwen3-0.6B-4bit", "gemma-4-e2b-it-4bit", "SmolVLM-256M-Instruct-4bit"] {
            try await checkModel(key, file)
        }
    }

    static func checkModel(_ key: String, _ file: ChatAttachment) async throws {
        let history = root.appendingPathComponent(key)
        let d = Workspace(historyFolder: history)
        defer { d.stop() }
        d.isolatedHome = root
        guard let model = d.models.first(where: { $0.key == "mlx-community--" + key }) else { throw ChatFailure("missing \(key)") }
        d.selected = model.id
        d.page = .chat
        d.port = Int.random(in: 49152...61000)
        d.filesToSend = [file]
        try require(!d.needsPDFReview, "Clean scan unexpectedly requires review")
        let summary = try await ask(d, first)
        let chat = d.current!
        d.newChat()
        d.openChat(chat)
        let details = try await ask(d, second)
        try require(details.text != summary.text && details.text.contains("1,294.36") && details.text.contains("2026")
                    && details.documentReply?.files(in: d.turns).first?.id == file.id, "details must contain source facts")
        if key.hasPrefix("Qwen") {
            try require(details.documentReply?.original == nil, "Qwen should answer directly")
            try await snapshot(d, "Details")
            let amount = try await ask(d, "What is the balance due?")
            try require(amount.text.contains("1,294.36"), "wrong amount")
            let absent = try await ask(d, "What phone number is listed in this document?")
            try require(!absent.text.contains("1,294.36") && !absent.text.contains("555-"), "invented phone")
        }
        let reopened = Workspace(historyFolder: history)
        reopened.openChat(chat)
        try require(reopened.turns[2].files.isEmpty && reopened.turns[3].documentReply?.files(in: reopened.turns).first?.text == file.text,
                    "save source without copying attachments")
        if !d.idle { d.stop(); try await wait(d) { d.idle } }
        print("PASS \(key) document follow-up and restored links")
    }

    static func cases(_ file: ChatAttachment) async throws {
        let d = Workspace(historyFolder: root.appendingPathComponent("Cases"))
        let previous = "The document is likely a notice and it may include other information about the tax year."
        let pair = [Turn(role: "user", text: first, files: [file]), Turn(role: "assistant", text: previous)]
        let input = pair + [Turn(role: "user", text: second)]
        let prompt = ChatPrompt(input)
        try require(prompt.turns.count == 1 && prompt.turns[0].content.contains(second) && !prompt.turns[0].content.contains(previous)
                    && prompt.turns[0].content.components(separatedBy: "1,294.36").count == 2, "source once, no stale model prose")
        try require(ChatPrompt(input, tools: true).document == nil, "tools")
        let conversation = pair + [Turn(role: "user", text: "Write a story about a train"),
                                   Turn(role: "assistant", text: "The train crossed a bridge.")]
        let newTopic = ChatPrompt(conversation + [Turn(role: "user", text: "Tell me more")])
        try require(newTopic.document == nil && newTopic.turns.count == 5, "old document hijacked the next topic")
        let edit = ChatPrompt(pair + [Turn(role: "user", text: "Rewrite your last answer in French")])
        try require(edit.turns.count == 3 && edit.turns[1].text == previous, "preserve prior model answer for edits")
        let photo = ChatAttachment(kind: .image, name: "Picture", data: [Data([1])])
        try require(ChatPrompt(pair + [Turn(role: "user", text: second, files: [photo])]).document == nil, "image alignment")
        let another = ChatAttachment(kind: .document, name: "Inventory.txt", text: "Orange desks in Denver.")
        let next = pair + [Turn(role: "user", text: first, files: [another])]
        try require(!ChatPrompt(next).turns[0].content.contains("1,294.36"), "stale file")
        let comparison = ChatPrompt(next + [Turn(role: "assistant", text: "A list."), Turn(role: "user", text: "Compare both files")])
        try require(comparison.document?.fileIDs == [file.id, another.id], "file scope")
        d.turns = input + [Turn(role: "assistant", text: previous, documentReply: prompt.document)]
        d.checkDocumentReply()
        try require(d.turns.last?.documentReply?.original == previous && d.turns.last?.text.contains("1,294.36") == true, "duplicate fallback")
        try await snapshot(d, "Evidence")
        d.turns = input + [Turn(role: "assistant", text: "The balance is $900.00", documentReply: prompt.document)]
        d.checkDocumentReply()
        try require(d.turns.last?.documentReply?.warning != nil && !d.turns.last!.text.contains("$900"), "invented amount")
        let lookup = DocumentReply(fileIDs: [file.id], task: .question)
        try require(lookup.issue(answer: "The balance is $580.00.", previous: "", question: "What is the balance due?", source: file.text) != nil,
                    "amount from wrong row")
        let scan = ChatAttachment(kind: .document, name: "Scan.pdf", text: "Notice\u{c}Balance due\n$50.20", pdf: PDFReport(pages: 2, scans: 2))
        let lines = DocumentReply.excerpts([scan], question: "How much do I owe?")
        try require(lines.contains("Page 2") && lines.contains("Balance due\n$50.20"), "label on the preceding line")
        d.turns = input + [Turn(role: "assistant", text: previous)]
        d.openFreshDraft()
        try require(d.prompt == second && d.filesToSend.first?.id == file.id && d.turns.isEmpty, "recover old chats")
        print("PASS context, sources, tools, mixed media, file changes, duplicate and unsupported amount handling")
    }
}
