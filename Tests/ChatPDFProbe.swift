import AppKit
import PDFKit

@main @MainActor
struct ChatPDFProbe {
    static func main() async throws {
        _ = NSApplication.shared
        let folder = Bundle.main.bundleURL
        let attachment = ChatAttachment(kind: .document, name: "Support guide.pdf", text: "HIDDEN_ATTACHMENT",
                                        pdf: PDFReport(pages: 1))
        var turns = [Turn(role: "user", text: "STARTTOKEN • What does the manual say?", files: [attachment])]
        let request = """
            ## Checking the service
            Open **Settings** and review the *current* status. See the [guide](https://example.invalid/view?token=HIDDEN_TOKEN).

            | Location | Status | Time |
            | --- | --- | --- |
            | East | Ready | 8 am |
            | West | Pending | 9 am |

            1. Sign in to your account.
            2. Check for updates.

            > Call the service desk if you need help.

            \u{60}\u{60}\u{60}swift
            let message = "Keep this code"
            print(message)
            \u{60}\u{60}\u{60}
            """
        let doc = DocumentReply(fileIDs: [attachment.id], task: .question, method: .full,
                                passages: DocumentPassage.pages(attachment))
        turns.append(Turn(role: "assistant", text: request, documentReply: doc))
        turns.append(Turn(role: "user", text: "Tell me more. Résumé • 東京 • 서울 • مرحبًا"))
        turns.append(Turn(role: "assistant", text: "A message with a long identifier\n" +
                        String(repeating: "abc12345", count: 155) + "WRAPEND", hitReplyLimit: true,
                        firstAttempt: "Preserved earlier answer"))
        turns.append(Turn(role: "user", text: "Check the connection."))
        turns.append(Turn(role: "assistant", text: "Connection ready.",
                          toolActivity: [ChatToolUse(name: "Service health", state: .completed)]))
        turns.append(Turn(role: "user", text: "Show the matching field."))
        turns.append(Turn(role: "assistant", text: "Request number 42", documentReply: DocumentReply(
            fileIDs: [], task: .question, original: "Initial value", warning: "Check this number.",
            collection: "PRIVATE_COLLECTION_ID", collectionName: "Manuals",
            matches: [KnowledgeHit(fileID: "HIDDEN_ID", name: "Notes", page: 4, start: 0, text: "HIDDEN_SOURCE")])))
        for i in 1...50 {
            turns.append(Turn(role: "user", text: "Question \(i) about the guide."))
            turns.append(Turn(role: "assistant", text: "Reply marker Z\(1000 + i)X. Details for this step."))
        }
        turns.append(Turn(role: "user", text: "Can you give me all the examples?"))
        turns.append(Turn(role: "assistant", text: (1...170).map { "Example Y\(2000 + $0)B. This list spans multiple pages." }.joined(separator: "\n") + "\nENDTOKEN"))
        let input = ChatPDF(title: "Service desk / field notes", model: "Qwen3 0.6B", updated: Date(), turns: turns)
        precondition(!input.filename.contains("/"))
        let output = folder.appendingPathComponent("chat.pdf")
        try await Task.detached { try input.write(to: output) }.value
        let pdf = PDFDocument(url: output)!
        let body = pdf.string!
        for word in ["STARTTOKEN", "ENDTOKEN", "East", "Ready", "Pending", "Keep this code", "WRAPEND", "Service health",
                     "Preserved earlier answer", "Initial value", "Reply limit reached", "Support guide.pdf", "Notes", "Page 4"] {
            precondition(body.contains(word), "Lost \(word)")
        }
        for hidden in ["HIDDEN_ATTACHMENT", "PRIVATE_COLLECTION_ID", "HIDDEN_SOURCE", "HIDDEN_ID", "HIDDEN_TOKEN"] {
            precondition(!body.contains(hidden), "Private data exposed")
        }
        var position = body.startIndex
        for marker in (1...50).map({ "Z\(1000+$0)X" }) + (1...170).map({ "Y\(2000+$0)B" }) {
            guard let range = body.range(of: marker, range: position..<body.endIndex) else { fatalError("Missing \(marker)") }
            position = range.upperBound
        }
        let mode = try FileManager.default.attributesOfItem(atPath: output.path)[.posixPermissions] as? Int
        precondition(mode == 0o600)
        for n in 0..<pdf.pageCount {
            precondition(pdf.page(at: n)?.string?.contains("Page \(n + 1)") == true)
        }
        do { try input.write(to: folder.appendingPathComponent("no-such-folder/nofile.pdf")); fatalError("Write failure ignored") }
        catch {}
        print("PASS PDF", input.messages.count, "messages", pdf.pageCount, "pages, order, flags, citations, Unicode, limits and privacy")
    }
}
