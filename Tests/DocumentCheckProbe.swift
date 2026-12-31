import Foundation

/// Adversarial form fixtures contain no user data. Test the prompt builder,
/// retrieval, decision to quote a source and conversation scope together.
@main @MainActor
struct DocumentCheckProbe {
    static func main() async throws {
        let file = ChatAttachment(kind: .document, name: "Record.pdf", text: """
            Permit office
            Permit ID number:
            P-111
            Person to contact:
            Name: Alex
            ID number: 222
            Telephone: 555-1234
            Status at issue:
            Approved
            Effective date:
            May 1, 2020
            Renewal authorized:
            No
            Fee waived:
            Yes
            The license was granted for the period listed in this letter.
            """, pdf: PDFReport(pages: 1))
        let other = ChatAttachment(kind: .document, name: file.name, text: """
            Renewal authorized:
            Yes
            Fee waived:
            No
            """)
        let retriever = DocumentRetriever(semantic: false)
        precondition(DocumentReply.amounts("Fee (paid $30.00)") == ["$30.00"])
        precondition(DocumentReply.amounts("Net ($30.00)") == ["($30.00)"])
        let longPage = "Statement\n" + String(repeating: "Payment instructions.\n", count: 95) + "Total due\n$380.00"
        precondition(DocumentReply.excerpt(longPage).contains("Total due\n$380.00"))
        var history = [Turn]()
        func ask(_ q: String, _ attachments: [ChatAttachment] = []) async throws -> String {
            let new = Turn(role: "user", text: q, files: attachments)
            let input = history + [new]
            let prompt = try await ChatPrompt(input, useSavedFiles: true).grounded(in: input, using: retriever, budget: 8000)
            guard var doc = prompt.document else { return "ordinary" }
            let result = DocumentCheck.review(question: q, previous: prompt.topic, document: doc, files: doc.files(in: input))
            doc.fromSearch = result != nil
            let answer = result?.text ?? "model"
            history = input + [Turn(role: "assistant", text: answer, documentReply: doc)]
            return (result?.note ?? "") + "\n" + answer
        }
        let letter = ChatAttachment(kind: .document, name: "Approval.pdf", text: """
            Date:
            11/09/2024
            Effective date of coverage:
            Septemher 17, 2024
            Expiry date:
            April 3, 2025
            """, pdf: PDFReport(pages: 1, scans: 1))
        _ = try await ask("What is the document about?", [letter])
        precondition(history.last?.documentReply?.task == .overview)
        for q in ["When did they get coverage?", "OK. Answer the question", "Please answer my question"] {
            let date = try await ask(q)
            precondition(date.contains("September 17, 2024") && date.contains("Septemher 17, 2024"))
            precondition(!date.contains("11/09/2024") && !date.contains("April"))
        }
        let unrelated = try await ask("When did they renew coverage?")
        precondition(!unrelated.contains("Septemher") && !unrelated.contains("11/09/2024"))
        let changed = try await ask("Answer my question", [other])
        precondition(!changed.contains("Septemher"))
        history = []
        let ids = try await ask("What's the ID number?", [file])
        precondition(ids.contains("P-111") && ids.contains("Person to contact › ID number: 222") && !ids.contains("555-1234"), "ID scope")
        let direct = try await ask("What is the contact ID?")
        precondition(direct.contains("222") && !direct.contains("111"))
        let missing = try await ask("What is their EIN?")
        precondition(!missing.contains("222") && !missing.contains("111") && !missing.contains("555"))
        let correction = try await ask("It says fee waived is yes")
        precondition(correction.contains("Fee waived: Yes") && !correction.contains("222"))
        let edit = try await ask("How do I replace my ID?")
        precondition(edit.contains("model"))
        let broad = try await ask("What other important information is in here like")
        precondition(broad.contains("Status at issue: Approved") && broad.contains("Renewal authorized: No"))
        let targeted = try await ask("Give me shipping details")
        precondition(targeted.contains("model") && history.last?.documentReply?.task == .question)
        let status = try await ask("Is their permit still valid?")
        precondition(status.contains("changed") && status.contains("Approved"))
        let challenged = try await ask("Are you sure about that?")
        precondition(challenged.contains("changed") && challenged.contains("Approved") && !challenged.contains("222"))
        let encoded = try PropertyListEncoder().encode(history)
        history = try PropertyListDecoder().decode([Turn].self, from: encoded)
        let corrected = try await ask("It says fee waived is yes")
        precondition(corrected.contains("Fee waived: Yes") && corrected.contains("Approved"))
        let wrong = try await ask("No, it says renewal authorized is yes")
        precondition(wrong.contains("Renewal authorized: No") && !wrong.contains("Renewal authorized: Yes"))
        let new = try await ask("It says renewal authorized is no", [other])
        precondition(new.contains("Renewal authorized: Yes") && !new.contains("Approved"))
        let dispute = try await ask("Check your answer again")
        precondition(dispute.contains("Renewal authorized: Yes") && !dispute.contains("Approved"))
        let switched = ChatPrompt.priorTopic(in: history, collection: "different", question: "Are you sure?")
        precondition(switched == nil)
        let tool = ChatPrompt(history + [Turn(role: "user", text: "Check your answer")], tools: true)
        precondition(tool.document == nil)
        let doc = DocumentReply(fileIDs: [], task: .question, collection: "a",
                                matches: [KnowledgeHit(fileID: "a1", name: "One", page: 2, start: 0, text: "Order number: B-9"),
                                          KnowledgeHit(fileID: "a2", name: "Two", page: 3, start: 0, text: "Order number: A-8")])
        let duplicate = DocumentCheck.review(question: "What is the order number?", previous: nil, document: doc, files: [])
        precondition(duplicate?.text.contains("B-9") == true && duplicate?.text.contains("A-8") == true)
        let mixed = DocumentReply(fileIDs: [], task: .question, collection: "a",
                                  matches: [KnowledgeHit(fileID: "a1", name: "One", page: 2, start: 0, text: "Permit status: Approved"),
                                            KnowledgeHit(fileID: "a2", name: "Two", page: 3, start: 0, text: "We determined that the agency was exempt from the city tax.")])
        let dates = DocumentCheck.review(question: "Are they tax exempt now?", previous: nil, document: mixed, files: [])
        precondition(dates?.text.contains("determined") == true && dates?.text.contains("Approved") == false)
        print("PASS competing dates, OCR hints, retries, field scope, missing IDs, challenges, archived chat, switched file, collection conflicts and tools")
    }
}
