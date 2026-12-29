import SwiftUI
import PDFKit

/// Corrections affect one pending attachment only. The original and old replies stay intact.
struct PDFReview: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let report: PDFReport
    let save: (String) throws -> Void
    @State private var pages: [String]
    @State private var index: Int
    @State private var pending: Set<Int>
    @State private var failure = ""
    @State private var zoom = false
    @State private var image: NSImage?

    init(name: String, text: String, report: PDFReport, save: @escaping (String) throws -> Void) {
        self.name = name
        self.report = report
        self.save = save
        let parts = text.components(separatedBy: "\u{c}")
        let checks = report.needsReview ? report.reviewPages.filter { parts.indices.contains($0 - 1) } : []
        _pages = State(initialValue: parts)
        _pending = State(initialValue: Set(checks))
        _index = State(initialValue: (checks.first ?? 1) - 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: name).font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { index -= 1 } label: { Label("Previous page", systemImage: "chevron.left") }
                    .labelStyle(.iconOnly).disabled(index == 0)
                Picker("Page", selection: $index) {
                    ForEach(pages.indices, id: \.self) { i in
                        Text("Page \(i + 1) of \(pages.count)" + (pending.contains(i + 1) ? " · Check" : "")).tag(i)
                    }
                }.labelsHidden().frame(width: 170)
                Button { index += 1 } label: { Label("Next page", systemImage: "chevron.right") }
                    .labelStyle(.iconOnly).disabled(index + 1 == pages.count)
            }
            if pending.contains(index + 1) {
                Label("Some text was hard to read. Check the names, numbers and rows.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                Text("Fix any mistakes on the right. Your original PDF stays the same.").foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                VStack(alignment: .leading) {
                    HStack {
                        Text("Original page").font(.headline)
                        Spacer()
                        Button(zoom ? "Fit Page" : "Zoom In") { zoom.toggle() }.buttonStyle(.link).disabled(image == nil)
                    }
                    if let image {
                        GeometryReader { box in
                            ScrollView([.horizontal, .vertical]) {
                                Image(nsImage: image).resizable().scaledToFit()
                                    .frame(width: box.size.width * (zoom ? 2.4 : 1), height: box.size.height * (zoom ? 2.4 : 1))
                            }.id(index)
                        }
                    } else {
                        Text("Open the original PDF to check this page.").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                Divider()
                VStack(alignment: .leading) {
                    Text("Text the model will use").font(.headline)
                    TextEditor(text: $pages[index]).font(.body).disableAutocorrection(true)
                        .padding(6).background(.background, in: .rect(cornerRadius: 8)).id(index)
                }
            }
            if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
            HStack {
                if !pending.isEmpty { Text("Pages left to check · \(pending.count)").foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(actionLabel) {
                    var remaining = pending
                    remaining.remove(index + 1)
                    if let page = remaining.min() {
                        pending = remaining
                        index = page - 1
                    } else {
                        do { try save(pages.joined(separator: "\u{c}")); dismiss() }
                        catch { failure = error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent)
            }
        }
        .padding(22).frame(width: 890, height: 620)
        .task(id: index) {
            zoom = false
            image = nil
            guard let url = report.original, url.isFileURL, let pdf = PDFDocument(url: url),
                  pdf.pageCount == pages.count, let page = pdf.page(at: index) else { return }
            image = page.thumbnail(of: CGSize(width: 1900, height: 2100), for: .cropBox)
        }
    }

    private var actionLabel: String {
        if pending.isEmpty { return "Use This Text" }
        if !pending.contains(index + 1) { return "Go to Page to Check" }
        return pending.count == 1 ? "I Checked This Text" : "Checked · Next Page"
    }
}
