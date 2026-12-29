import SwiftUI

/// The app owns the source links. Model output cannot supply a path or a URL.
struct DocumentSourcesView: View {
    let files: [ChatAttachment]
    @State private var preview: ChatAttachment?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(files) { file in
                Button { preview = file } label: {
                    Label {
                        Text(verbatim: "View source · " + file.name).lineLimit(1).truncationMode(.middle)
                    } icon: { Image(systemName: "doc.text.magnifyingglass") }
                }.buttonStyle(.link).help("See the text used for this reply")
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
    let warning: String
    let original: String
    @State private var showAnswer = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("MLX Pro · From your files").font(.headline)
                Spacer()
                CopyText(value: text, label: "Copy file text").labelStyle(.iconOnly)
            }
            Text(verbatim: warning + " Here’s the text from your files.").font(.callout).foregroundStyle(.secondary)
            Text(verbatim: text).font(.system(size: 15)).lineSpacing(3).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if !original.isEmpty {
                DisclosureGroup("Show model reply", isExpanded: $showAnswer) {
                    Text(verbatim: original).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.font(.callout)
            }
        }
    }
}
