import SwiftUI

/// Deterministic keyword retrieval from this window's loaded text. No model,
/// connector, persistent index or cross-project search.
struct SourceHit: Sendable {
    let file: String
    let page: Int?
    let text: String
    let matches: Int
    var label: String { file + (page.map { " · Page \($0)" } ?? "") }

    private static let common: Set<String> = ["a", "an", "and", "are", "can", "could", "do", "for", "from",
        "give", "how", "i", "in", "is", "it", "me", "my", "of", "on", "or", "please", "show", "tell", "the", "this",
        "to", "was", "what", "when", "where", "which", "with", "you", "your"]
    private static func terms(_ text: String) -> Set<String> {
        Set(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)).subtracting(common)
    }

    static func search(_ query: String, sources: [TrainingSource]) -> [SourceHit] {
        let words = terms(query)
        guard !words.isEmpty else { return [] }
        var result: [SourceHit] = []
        for file in sources {
            let pages = file.pdf == nil ? [file.text] : file.text.components(separatedBy: "\u{c}")
            for (index, page) in pages.enumerated() {
                if Task.isCancelled { return [] }
                let lines = page.components(separatedBy: .newlines)
                var heading: String?
                var lastEnd = -1
                for (line, value) in lines.enumerated() {
                    let table = value.hasPrefix("| ") && value.hasSuffix(" |")
                    if !table { heading = nil }
                    else if heading == nil { heading = value; continue }
                    let quote = heading.map { $0 + "\n" + value } ?? value
                    let count = words.intersection(terms(quote)).count
                    guard count > 0 else { continue }
                    var text = quote
                    if !table {
                        let end = min(lines.count - 1, line + 1)
                        if line <= lastEnd { continue }
                        text = lines[max(0, line - 1)...end].joined(separator: "\n")
                        lastEnd = end
                    }
                    result.append(.init(file: file.name, page: file.pdf == nil ? nil : index + 1,
                                        text: text, matches: count))
                }
            }
        }
        return Array(result.sorted { $0.matches > $1.matches }.prefix(12))
    }
}

struct FindSourceButton: View {
    let sources: [TrainingSource]
    var initial = ""
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: { Label("Find in Files", systemImage: "doc.text.magnifyingglass") }
            .sheet(isPresented: $showing) { SourceSearch(sources: sources, query: initial) }
    }
}

struct SourceSearch: View {
    @Environment(\.dismiss) private var dismiss
    let sources: [TrainingSource]
    @State var query: String
    @State private var results: [SourceHit] = []
    @State private var looking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Find in Files").font(.title2.bold())
            Text("Search the text on this Mac. Check amounts against the original page. A scan can miss a digit.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Enter a name, number or words from the page", text: $query)
                .textFieldStyle(.roundedBorder).controlSize(.large)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if looking { ProgressView().controlSize(.small) }
                    else if results.isEmpty {
                        Text(query.isEmpty ? "Try a few words, like “total due”." : "No matching text. Try fewer words or check the original page.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(results.indices, id: \.self) { i in
                        let hit = results[i]
                        Panel {
                            Text(verbatim: hit.label).font(.headline)
                            Text(verbatim: hit.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(24).frame(width: 630, height: 520)
        .task(id: query) {
            looking = true
            results = []
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            let task = Task.detached(priority: .userInitiated) { [sources, query] in
                SourceHit.search(query, sources: sources)
            }
            let found = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            results = found
            looking = false
        }
    }
}
