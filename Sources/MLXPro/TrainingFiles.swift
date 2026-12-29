import SwiftUI

struct TrainingFile: Identifiable {
    enum Key: Hashable { case file(UUID), legacy(String) }
    let id: Key
    let setID: UUID
    var name: String
    let attachment: TrainingSource?
    var examples: [TrainingExample] = []

    var approved: Int { examples.filter(\.approved).count }
    var counts: String {
        let checks = examples.filter(\.forChecking).count
        let pending = examples.count - approved - checks
        return "\(pending) draft\(pending == 1 ? "" : "s") · \(approved) approved" + (checks == 0 ? "" : " · \(checks) test only")
    }
    var older: Bool { if case .legacy = id { return true }; return false }

    static func list(for set: TrainingSet, attached: [TrainingSource]) -> [TrainingFile] {
        var files = attached.map { TrainingFile(id: .file($0.id), setID: set.id, name: $0.name, attachment: $0) }
        var indices = Dictionary(uniqueKeysWithValues: files.enumerated().map { ($1.id, $0) })
        for example in set.examples {
            let key: Key
            if let fileID = example.fileID { key = .file(fileID) }
            else if !example.excerpt.isEmpty && !example.sourceName.isEmpty && example.sourceName != "Pasted notes" {
                // 0.6.0 saved names only. Never merge these with newer imports.
                key = .legacy(example.sourceName)
            } else { continue }
            let i = indices[key] ?? files.count
            if i == files.count {
                files.append(TrainingFile(id: key, setID: set.id, name: example.sourceName, attachment: nil))
                indices[key] = i
            }
            if !example.excerpt.isEmpty { files[i].name = example.sourceName }
            files[i].examples.append(example)
        }
        return files
    }
}

struct TrainingFiles: View {
    @EnvironmentObject private var d: Workspace
    @ObservedObject var s: TrainingStudio
    @State private var preview: TrainingFile?
    @State private var removing: TrainingFile?
    @State private var expanded = false

    var body: some View {
        let files = s.filesInSet
        if !files.isEmpty {
            Group {
                if s.stage == .add || files.count <= 2 {
                    rows(files)
                } else {
                    DisclosureGroup("Files in this set (\(files.count))", isExpanded: $expanded) {
                        rows(files).padding(.top, 8)
                    }
                }
            }
            .sheet(item: $preview) { file in
                let quotes = file.examples.map { example in
                    let page = example.pageNumber.map { "Page \($0)\n" } ?? ""
                    return page + example.question + "\n" + example.answer
                }.joined(separator: "\n\n")
                if let source = file.attachment, let report = source.pdf, file.examples.isEmpty, !d.trainingLocked {
                    PDFReview(name: file.name, text: source.text, report: report) { try s.reviewPDF(source.id, text: $0) }
                } else {
                    DocumentPreview(name: file.name, text: file.attachment?.text ?? quotes, pdf: file.attachment?.pdf,
                                    savedOnly: file.attachment == nil)
                }
            }
            .alert("Remove this file from training?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), presenting: removing) { file in
                Button("Cancel", role: .cancel) {}
                Button("Remove File", role: .destructive) { remove(file) }
            } message: { file in
                Text("“\(file.name)” in \(s.current.name)\n\(file.counts)\n\n" +
                     (file.older ? "Older examples with this file name are grouped together. " : "") +
                     "This deletes these examples and their saved quotes from this set. Your original file, past exports and trained add-ons stay as they are.")
            }
        }
    }

    private func rows(_ files: [TrainingFile]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(files) { file in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.text").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                            if !file.examples.isEmpty {
                                Text((file.older ? "Older files with this name · " : "") + file.counts)
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            if let source = file.attachment, s.stage == .add {
                                Text(source.pdf?.summary ?? "\(source.text.count.formatted()) characters")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button(file.attachment == nil ? "View Examples" : file.attachment?.pdf?.needsReview == true ? "Check Text" : "View") { preview = file }
                        Button(file.examples.isEmpty ? "Remove File" : "Remove File…") {
                            if file.examples.isEmpty { remove(file) }
                            else { removing = file }
                        }.disabled(d.trainingLocked).accessibilityLabel("Remove file \(file.name) from training")
                    }
                    if let note = file.attachment?.pdf?.notice, !note.isEmpty, s.stage == .add {
                        Label(note, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func remove(_ file: TrainingFile) {
        guard !d.trainingLocked else { return }
        do {
            try s.removeFile(file)
            if s.stage == .train { d.trainingDefaults() }
        } catch { d.problem = error.localizedDescription }
    }
}

struct DocumentPreview: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let text: String
    let pdf: PDFReport?
    var savedOnly = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(verbatim: name).font(.title2.bold()).lineLimit(2)
                Spacer()
                FindSourceButton(sources: [TrainingSource(name: name, text: text, pdf: pdf)])
            }
            if savedOnly { Text("Only the saved questions and answers are shown.").foregroundStyle(.secondary) }
            if let pdf {
                Text(pdf.summary).font(.headline)
                if pdf.needsReview {
                    Label("This is a saved copy. For a new scan, attach the PDF again in a new chat.", systemImage: "exclamationmark.triangle")
                }
                if !pdf.notice.isEmpty { Text(pdf.notice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Divider()
            ScrollView {
                if pdf != nil {
                    let pages = text.components(separatedBy: "\u{c}")
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(pages.indices, id: \.self) { i in
                            VStack(alignment: .leading, spacing: 9) {
                                Text("Page \(i + 1)").font(.headline).foregroundStyle(.secondary)
                                if pages[i].isEmpty { Text("No text found").foregroundStyle(.secondary) }
                                let sections = pages[i].components(separatedBy: "\n\n")
                                ForEach(sections.indices, id: \.self) { index in
                                    section(sections[index])
                                }
                                Divider()
                            }
                        }
                    }.textSelection(.enabled)
                } else {
                    Text(verbatim: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(24).frame(width: 610, height: 490)
    }

    @ViewBuilder private func section(_ text: String) -> some View {
        let lines = text.components(separatedBy: "\n")
        if lines.count > 1 && lines.allSatisfy({ $0.hasPrefix("| ") && $0.hasSuffix(" |") }) {
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(lines.indices, id: \.self) { row in
                        let cells = String(lines[row].dropFirst(2).dropLast(2)).components(separatedBy: " | ")
                        GridRow {
                            ForEach(cells.indices, id: \.self) { col in
                                Text(verbatim: cells[col].replacingOccurrences(of: "\\|", with: "|"))
                                    .fontWeight(row == 0 ? .semibold : .regular)
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .frame(maxWidth: 220, alignment: .leading)
                            }
                        }.background(row.isMultiple(of: 2) ? Color.secondary.opacity(0.08) : .clear)
                    }
                }
            }
        } else if !text.isEmpty {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
