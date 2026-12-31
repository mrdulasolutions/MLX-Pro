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
        print(d.model!.title, answer.documentReply?.isExcerpt == true ? "file search" : "model reply", answer.text.prefix(750))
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
        try await retrieval()
        for key in ["Qwen3-0.6B-4bit", "gemma-4-e2b-it-4bit", "SmolVLM-256M-Instruct-4bit"] {
            try await checkModel(key, file)
        }
    }

    static func manual() -> ChatAttachment {
        var pages = (1...36).map { number in
            String(repeating: "Section \(number). The red warehouse accepts freight from the harbor. Check stock records and delivery logs.\n", count: 3)
        }
        pages[14] = "Free parking for visitors is located behind the north entrance."
        pages[22] = "Parts register\nCode ZX-081 | Pump seal | Order quantity 25 | Delivered 22"
        pages[31] = "Safety equipment\nThe spare helmet is stored in locker HOPPER."
        return ChatAttachment(kind: .document, name: "Manual.pdf", text: pages.joined(separator: "\u{c}"),
                              pdf: PDFReport(pages: pages.count, scans: 0))
    }

    static func retrieval() async throws {
        let file = manual()
        let retriever = DocumentRetriever()
        let topic = "Where can guests leave their cars without paying?"
        let result = try await retriever.retrieve(files: [file], query: topic, task: .question, budget: 3400)
        print("Search", result.method.rawValue, result.passages.compactMap(\.page))
        try require(result.method == .hybrid && result.passages.contains { $0.page == 15 }, "semantic match")
        let question = "How many ZX-081 seals arrived?"
        let exact = try await retriever.retrieve(files: [file], query: question, task: .question, budget: 3400)
        try require(exact.passages.first?.page == 23 && exact.passages.count <= 8 &&
                    exact.passages.allSatisfy { $0.text(in: file)?.contains("\u{c}") == false }, "code and page match")
        let turns = [Turn(role: "user", text: question, files: [file])]
        let input = try await ChatPrompt(turns).grounded(in: turns, using: retriever, budget: 3400)
        try require(input.sources.joined().contains("Page 23") && input.sources.joined().utf8.count < 3800 &&
                    input.sources.joined().contains("Delivered 22") && !input.sources.joined().contains(file.text), "unbounded prompt")
        let supplement = ChatAttachment(kind: .document, name: "Orders.txt", text: "ZX-081. A second shipment is expected next week.")
        let comparison = try await retriever.retrieve(files: [file, supplement], query: question, task: .question, budget: 3400)
        try require(Set(comparison.passages.map(\.fileID)) == Set([file.id, supplement.id]), "include both files")
        let keywords = DocumentRetriever(semantic: false)
        let fallback = try await keywords.retrieve(files: [file], query: "ZX-081", task: .question, budget: 3400)
        try require(fallback.method == .keyword && fallback.passages.first?.page == 23, "keyword fallback")
        var edited = file
        edited.text = file.text.replacingOccurrences(of: "Delivered 22", with: "Delivered 19")
        let newer = try await retriever.retrieve(files: [edited], query: question, task: .question, budget: 3400)
        try require(newer.passages.first?.text(in: edited)?.contains("Delivered 19") == true, "stale text")
        let missing = try await keywords.retrieve(files: [file], query: "xylophone", task: .question, budget: 3400)
        try require(missing.passages.isEmpty, "no keyword hits")
        let overview = try await retriever.retrieve(files: [file], query: "Summary", task: .overview, budget: 4500)
        try require(overview.method == .overview && overview.passages.first?.page == 1 &&
                    overview.passages.last?.page == 36, "overview must cover the end")
        let long = ChatAttachment(kind: .document, name: "Book.txt", text: String(repeating: "国🌊café", count: 800))
        let chunks = DocumentPassage.pages(long)[0].chunks(in: long)
        try require(chunks.count > 5 && chunks.allSatisfy { $0.text(in: long) != nil && $0.bytes.count <= 900 } &&
                    chunks.last?.bytes.upperBound == long.text.utf8.count, "multibyte boundary")
        print("PASS hybrid search, paraphrase, code, page, budget, edit, Unicode, fallback, overview")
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
        for _ in 0..<2 {
            let count = d.turns.count
            d.prompt = "ok"
            d.send()
            try await wait(d) { !d.chatBusy && d.turns.count == count + 2 }
            let answer = d.turns.last!
            print(key, "acknowledgment", answer.text.prefix(150))
            try require(answer.documentReply == nil && !answer.repeating && !d.sameAnswerAgain &&
                        answer.text != d.turns[count - 1].text &&
                        !answer.text.contains("1,294.36") && !answer.text.contains("2026") &&
                        !answer.text.isEmpty && answer.text.count < 150, "acknowledgment repeated document")
        }
        let followUp = try await ask(d, "What is the balance due?")
        try require(followUp.documentReply?.fileIDs == [file.id] && followUp.text.contains("1,294.36"),
                    "lost document after acknowledgments")
        let overview = try await ask(d, "no the question was what is this document")
        try require(overview.documentReply?.task == .overview, "wrong task for corrected question")
        d.newChat()
        d.openChat(chat)
        let direct = try await ask(d, "how much is it")
        if direct.documentReply?.isExcerpt == true {
            try require(direct.documentReply?.original != nil && direct.text.contains("1,294.36") &&
                        direct.text.contains("1,874.36") && direct.text.contains("580.00") &&
                        !direct.text.contains("Property: 76"), "show competing amount rows without a full recap")
            try await snapshot(d, "Amounts-" + key)
        } else {
            let citation = direct.documentReply?.matchingLine(for: direct.text, in: [file])
            try require(citation != nil && file.text.contains(citation!) && direct.text.contains("1,294.36"),
                        "show the literal numeric source line for the balance")
        }
        try require(direct.documentReply?.passages?.first?.fileID == file.id && (d.lastPromptTokens ?? 0) > 0,
                    "follow-up must reach the selected model with source evidence")
        if key.hasPrefix("Qwen") {
            try require(direct.text.split(separator: "\n").first?.contains("1,294.36") == true &&
                        direct.text.split(whereSeparator: \.isWhitespace).count < 30 && !direct.text.contains("580.00"),
                        "price buried in repeated overview")
            try await snapshot(d, "Direct")
        }
        let missing = try await ask(d, "what is the late fee?")
        try require(missing.documentReply?.passages?.count == 1, "lost source for missing field")
        let reopened = Workspace(historyFolder: history)
        reopened.openChat(chat)
        try require(reopened.turns.last?.documentReply?.passages == missing.documentReply?.passages &&
                    reopened.turns.dropLast(2).last?.text == direct.text, "direct answer history")
        try require(reopened.turns[2].files.isEmpty && reopened.turns[3].documentReply?.files(in: reopened.turns).first?.text == file.text,
                    "save source without copying attachments")
        if key.hasPrefix("Qwen") {
            try require(!missing.text.contains("$"), "invented late fee")
            d.newChat()
            d.filesToSend = [manual()]
            let inventory = try await ask(d, "How many units were delivered for code ZX-081?")
            try require(inventory.documentReply?.method == .hybrid &&
                        inventory.documentReply?.passages?.first?.page == 23 && inventory.text.contains("22") &&
                        (d.lastPromptTokens ?? Int.max) < 1400, "retrieve and answer from the correct page")
            try await snapshot(d, "Inventory")
            let equipment = try await ask(d, "Where is the spare helmet stored?")
            try require(equipment.text.contains("HOPPER") && equipment.documentReply?.passages?.first?.page == 32,
                        "new question retrieves different evidence")
            d.prompt = "Look up ZX-081"
            d.send()
            d.cancelReply()
            try await Task.sleep(for: .milliseconds(200))
            try require(!d.chatBusy && d.prompt == "Look up ZX-081" && d.turns.count == 4, "cancel a search")
        }
        if !d.idle { d.stop(); try await wait(d) { d.idle } }
        print("PASS \(key) document follow-up and restored links")
    }

    static func cases(_ file: ChatAttachment) async throws {
        let d = Workspace(historyFolder: root.appendingPathComponent("Cases"))
        let previous = "The document is likely a notice and it may include other information about the tax year."
        let pair = [Turn(role: "user", text: first, files: [file]), Turn(role: "assistant", text: previous)]
        let input = pair + [Turn(role: "user", text: second)]
        let retriever = DocumentRetriever()
        let prompt = try await ChatPrompt(input).grounded(in: input, using: retriever, budget: 8000)
        try require(prompt.turns.count == 1 && prompt.turns[0].content.contains(second) && !prompt.turns[0].content.contains(previous)
                    && prompt.sources.joined().components(separatedBy: "1,294.36").count == 2, "source once, no stale model prose")
        try require(ChatPrompt(input, tools: true).document == nil, "tools")
        let targeted = ChatPrompt(pair + [Turn(role: "user", text: "Give details about the balance due")])
        try require(targeted.document?.task == .question, "specific details request became a generic recap")
        let bill = ChatAttachment(kind: .document, name: "Club", text: """
        Club dues | $400.00
        Already paid | $110.00
        Balance due | $290.00
        If paid by August 1 pay this amount | $270.00
        """)
        let prior = [Turn(role: "user", text: "what is this document", files: [bill]),
                     Turn(role: "assistant", text: previous)]
        func query(_ text: String) -> ChatPrompt { ChatPrompt(prior + [Turn(role: "user", text: text)]) }
        for text in ["How much?", "What do I owe?", "When is it due?", "Who wrote this?", "What is the late fee?"] {
            let answer = try await query(text).grounded(in: prior, using: retriever, budget: 8000)
            try require(answer.document?.method == .full && answer.turns.count == 1 &&
                        answer.turns[0].text.contains(text) && answer.sources.joined().contains(bill.text) &&
                        !answer.turns[0].text.contains("what is this document"), "lost scope on \(text)")
        }
        try require(query("Break it down").document?.task == .details, "breakdown became lookup")
        try require(query("Tell me more about it").document?.task == .details, "lost document follow-up")
        try require(query("Tell me more about the late fee").document?.task == .question, "lost named subject")
        try require(query("Repeat your last answer").turns.count == 3, "explicit replay")
        try require(ChatPrompt(prior + [Turn(role: "user", text: "how much is it")], tools: true).document == nil,
                    "intercepted tool request")
        let multi = [Turn(role: "user", text: "How much?", files: [bill, file])]
        let ready = try await ChatPrompt(multi).grounded(in: multi, using: retriever, budget: 8000)
        try require(ready.document?.passages?.map(\.fileID) == [bill.id, file.id] &&
                    ready.sources.joined().contains("290.00") && ready.sources.joined().contains("1,294.36"), "conflicting totals")
        let guarded = DocumentReply(fileIDs: [bill.id], task: .question)
        let expanded = DocumentReply(fileIDs: [bill.id], task: .details)
        try require(expanded.issue(answer: "Unit 28", previous: "", source: bill.text) != nil,
                    "one unrelated number is not a breakdown")
        let evidence = [(label: bill.name, text: bill.text)]
        try require(DocumentReply.amountChoices("$400.00", evidence: evidence)?.contains("Balance due | $290.00") == true,
                    "unlabeled total hides competing values")
        try require(DocumentReply.amountChoices("Balance due $290.00", evidence: evidence) == nil &&
                    DocumentReply.amountChoices("$900", evidence: evidence) == nil, "false alternatives")
        let lateFee = prior + [Turn(role: "user", text: "Is there a late fee?"),
                               Turn(role: "assistant", text: "I couldn’t find one.", documentReply: guarded)]
        let anotherQuestion = lateFee + [Turn(role: "user", text: "How much is it?")]
        let contextual = try await ChatPrompt(anotherQuestion).grounded(in: anotherQuestion, using: retriever, budget: 8000)
        try require(contextual.turns.count == 1 && contextual.referenceQuestion == "Is there a late fee?" &&
                    contextual.turns[0].text == "How much is it?" &&
                    !contextual.sources.joined().contains("couldn’t find one"),
                    "history separate from evidence")
        let legacy = [Turn(role: "user", text: "No, the question was what is this document", files: [bill]),
                      Turn(role: "assistant", text: previous, documentReply: guarded),
                      Turn(role: "user", text: "How much is it?")]
        let restored = try await ChatPrompt(legacy).grounded(in: legacy, using: retriever, budget: 8000)
        try require(restored.referenceQuestion == nil && restored.turns.count == 1, "legacy overview replayed as a topic")
        d.turns = Array(legacy.dropLast())
        d.useSavedFiles = false
        try require(d.chatInputTurns.isEmpty && d.turns.count == 2, "opt out of prior documents without losing history")
        d.useSavedFiles = true
        try require(d.chatInputTurns.count == 2, "restore prior documents")
        let oldChat = pair + [Turn(role: "user", text: "ok"), Turn(role: "assistant", text: previous),
                              Turn(role: "user", text: "ok"), Turn(role: "assistant", text: previous)]
        let resumed = ChatPrompt(oldChat + [Turn(role: "user", text: second)])
        try require(resumed.document?.fileIDs == [file.id] && resumed.turns.count == 1 &&
                    !resumed.turns[0].content.contains(previous), "restore file scope after an old repetition")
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
        var stuck = Turn(role: "assistant", text: "the same words again", documentReply: prompt.document)
        stuck.stoppedLoop = true
        d.turns = input + [stuck]
        d.endReply(restoreEmpty: false)
        try require(d.turns.last?.text == stuck.text, "idle cleanup rewrote saved chat")
        d.streaming = true
        d.endReply(restoreEmpty: false)
        try require(d.turns.last?.documentReply?.original == stuck.text && d.turns.last?.repeating == false &&
                    d.turns.last?.text.contains("1,294.36") == true, "lost the evidence after a generation loop")
        d.adapter = "failed-test-adapter"
        d.turns = input + [stuck]
        d.streaming = true
        d.endReply(restoreEmpty: false)
        try require(d.turns.last?.repeating == true, "lost the failed add-on marker")
        d.adapter = ""
        try require(guarded.issue(answer: "Phone: 555-1234", previous: "", source: bill.text) != nil,
                    "invented phone number")
        let scan = ChatAttachment(kind: .document, name: "Scan.pdf", text: "Notice\u{c}Balance due\n$50.20", pdf: PDFReport(pages: 2, scans: 2))
        let scanTurns = [Turn(role: "user", text: "What is due?", files: [scan])]
        let result = try await ChatPrompt(scanTurns).grounded(in: scanTurns, using: retriever, budget: 8000)
        try require(result.sources.joined().contains("Page 2\nBalance due\n$50.20"), "label on the preceding line")
        d.turns = input + [Turn(role: "assistant", text: previous)]
        d.openFreshDraft()
        try require(d.prompt == second && d.filesToSend.first?.id == file.id && d.turns.isEmpty, "recover old chats")
        print("PASS context, sources, tools, mixed media, file changes, duplicate and unsupported amount handling")
    }
}
