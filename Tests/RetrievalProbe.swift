import Foundation

/// Replay the original synthetic study through the app's actual retriever.
/// One record per PDF page makes the expected location unambiguous.
@main
struct RetrievalProbe {
    struct Suite: Decodable {
        let pages: [String]
        let exact: [String: Int]
        let meaning: [String: Int]
    }

    static func main() async throws {
        let suite = try JSONDecoder().decode(Suite.self, from: FileHandle.standardInput.readDataToEndOfFile())
        let file = ChatAttachment(kind: .document, name: "Study.pdf", text: suite.pages.joined(separator: "\u{c}"),
                                  pdf: PDFReport(pages: suite.pages.count, scans: 0))
        for semantic in [false, true] {
            let retriever = DocumentRetriever(semantic: semantic)
            for (name, cases) in [("exact", suite.exact), ("paraphrase", suite.meaning)] {
                var first = 0, inContext = 0
                for question in cases.keys.sorted() {
                    // Constrain the budget to exercise retrieval on the small fixture.
                    let result = try await retriever.retrieve(files: [file], query: question, task: .question, budget: 1400)
                    guard result.method == (semantic ? .hybrid : .keyword) else {
                        throw ChatFailure("Expected a different search method. Check for English sentence embeddings.")
                    }
                    let pages = result.passages.compactMap(\.page)
                    if pages.first == cases[question] { first += 1 }
                    if pages.contains(cases[question]!) { inContext += 1 }
                    else { print("Miss", name, question, pages) }
                }
                print(semantic ? "Hybrid" : "BM25", name, "first", first, "in prompt", inContext, "of", cases.count)
            }
        }
    }
}
