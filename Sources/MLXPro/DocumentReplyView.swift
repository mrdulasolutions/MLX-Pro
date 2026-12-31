import SwiftUI

/// The app owns the source links. Model output cannot supply a path or a URL.
struct DocumentSourcesView: View {
    let files: [ChatAttachment]
    let document: DocumentReply
    let answer: String
    @State private var preview: ChatAttachment?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if document.passages?.isEmpty == false || document.matches?.isEmpty == false {
                if let name = document.collectionName {
                    Label(name, systemImage: "books.vertical").foregroundStyle(.secondary)
                }
                if let line = document.matchingLine(for: answer, in: files) {
                    if !answer.contains(where: \.isLetter) {
                        Text("Check the label. The file may list several numbers.").foregroundStyle(.secondary)
                    }
                    Label {
                        Text(verbatim: line).textSelection(.enabled)
                    } icon: { Image(systemName: "text.quote") }
                    .foregroundStyle(.secondary).help("Line from the file with this number")
                }
                DisclosureGroup(document.matches == nil ? "See text sent to the model" : "Sources for this answer") {
                    ForEach(Array(document.evidence(in: files).enumerated()), id: \.offset) { index, item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: (document.matches == nil ? "" : "[\(index + 1)] ") + item.label).fontWeight(.medium)
                            Text(verbatim: item.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                    }
                }
                if document.method == .keyword {
                    Text("Used word matches only.").foregroundStyle(.secondary)
                } else if document.method == .overview {
                    Text("Only parts of this file fit. Ask about a topic to see more.").foregroundStyle(.secondary)
                }
            }
            ForEach(files) { file in
                Button { preview = file } label: {
                    Label {
                        Text(verbatim: "View source · " + file.name).lineLimit(1).truncationMode(.middle)
                    } icon: { Image(systemName: "doc.text.magnifyingglass") }
                }.buttonStyle(.link).help("Read the saved file text")
            }
            if files.contains(where: { ($0.pdf?.scans ?? 0) > 0 }) {
                Text("This scan may have errors. Check numbers against the original PDF.").foregroundStyle(.secondary)
            }
        }.font(.callout)
        .sheet(item: $preview) { file in
            DocumentPreview(name: file.name, text: file.text, pdf: file.pdf)
        }
    }
}

struct FileExcerptReply: View {
    let text: String
    let warning: String?
    let original: String?
    @State private var showAnswer = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("MLX Pro · From your files").font(.headline)
                Spacer()
                CopyText(value: text, label: "Copy file text").labelStyle(.iconOnly)
            }
            if let warning {
                Text(verbatim: warning).font(.callout).foregroundStyle(.secondary)
            }
            Text(verbatim: text).font(.system(size: 15)).lineSpacing(3).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let original, !original.isEmpty {
                DisclosureGroup("Show model reply", isExpanded: $showAnswer) {
                    Text(verbatim: original).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.font(.callout)
            }
        }
    }
}
