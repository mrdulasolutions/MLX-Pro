import SwiftUI

struct ReviewExamples: View {
    @ObservedObject var s: TrainingStudio
    @EnvironmentObject private var d: Workspace
    @State private var scope = 0
    @State private var search = ""
    @State private var removing: TrainingExample?
    @State private var exported: URL?

    private var visible: [TrainingExample] {
        s.current.examples.filter {
            (scope == 0 || (scope == 1 && !$0.approved && !$0.forChecking) ||
                (scope == 2 && $0.approved) || (scope == 3 && $0.forChecking)) && (search.isEmpty ||
                $0.question.localizedCaseInsensitiveContains(search) ||
                $0.answer.localizedCaseInsensitiveContains(search) ||
                $0.sourceName.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        Blurb("Check the answers", "Does each answer match the question? Fix mistakes and remove private details. Only approved examples go into training.")
        TrainingFiles(s: s)
        if let warning = s.current.warning {
            Label("Fix before training. " + warning, systemImage: "exclamationmark.triangle")
                .fixedSize(horizontal: false, vertical: true)
        }
        if s.current.examples.isEmpty {
            Panel {
                Label("No examples yet", systemImage: "text.bubble").font(.headline)
                Text("Add notes, write a question and answer, or choose a reply in Chat.")
                HStack {
                    Button("Add Info") { s.go(.add) }.buttonStyle(.borderedProminent)
                    Button("Write an Example…") { s.editor = TrainingExample(sourceName: "Written by you") }
                }
            }
        } else {
            HStack {
                Button("Write an Example…") { s.editor = TrainingExample(sourceName: "Written by you") }
                Button("Export Approved…") { export() }.disabled(s.approved == 0 || s.current.warning != nil)
                Spacer()
                Button("Next · Train") { d.trainingDefaults(); s.go(.train) }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(s.approved == 0 || s.current.warning != nil)
            }
            Text("Choose Test Only for a new question with a known answer. The model gets checked on it, but never practices it.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let exported {
                HStack {
                    Label("Saved a copy of the approved examples.", systemImage: "checkmark.circle")
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([exported]) }
                }
            }
            HStack {
                Picker("Show", selection: $scope) {
                    Text("All").tag(0)
                    Text("To check").tag(1)
                    Text("Approved").tag(2)
                    Text("Test only").tag(3)
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 365)
                TextField("Search examples", text: $search).textFieldStyle(.roundedBorder)
            }
            let examples = visible
            if examples.isEmpty {
                Text("No examples match this view.").foregroundStyle(.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 15) {
                    let numbers = Dictionary(uniqueKeysWithValues: s.current.approved.enumerated().map { ($1.id, $0 + 1) })
                    ForEach(examples) { example in
                        ExampleCard(example: example, number: numbers[example.id], edit: { s.editor = example },
                                    approve: { toggle(example) }, holdOut: { toggle(example, forCheck: true) },
                                    remove: { removing = example })
                    }
                }
            }
        }
        if s.approved > 0 {
            Text("Export saves a copy of these questions and answers as train.jsonl. Your source files stay out of the export.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Color.clear.frame(height: 0)
            .onChange(of: s.current.id) { _, _ in scope = 0; search = ""; exported = nil }
            .onChange(of: s.current.updated) { _, _ in exported = nil }
            .alert("Delete this example?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), presenting: removing) { example in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) {
                    do { try s.removeExample(example.id) }
                    catch { d.problem = error.localizedDescription }
                }
            } message: { example in Text(verbatim: String(example.question.prefix(160))) }
    }

    private func toggle(_ example: TrainingExample, forCheck: Bool = false) {
        var next = example
        next.approved = !forCheck && !example.approved
        next.checkOnly = forCheck && !example.forChecking
        do { try s.put(next) } catch { d.problem = error.localizedDescription }
    }

    private func export() {
        guard let folder = d.browse("Save approved examples in a new folder here") else { return }
        do { exported = try s.store.export(s.current, to: folder) }
        catch { d.problem = error.localizedDescription }
    }
}

private struct ExampleCard: View {
    let example: TrainingExample
    let number: Int?
    let edit: () -> Void
    let approve: () -> Void
    let holdOut: () -> Void
    let remove: () -> Void
    @State private var expanded = false

    var body: some View {
        Panel {
            HStack {
                Label(number.map { "Approved example \($0)" } ?? (example.forChecking ? "Test only" : "Needs review"),
                      systemImage: example.approved ? "checkmark.circle.fill" : "circle.dotted")
                    .font(.callout.weight(.medium))
                if !example.sourceName.isEmpty {
                    Text(verbatim: example.sourceLabel).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button { remove() } label: { Label("Delete example", systemImage: "trash").labelStyle(.iconOnly) }
                    .buttonStyle(.plain).help("Delete example")
            }
            Text(verbatim: example.question).font(.headline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: example.answer).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let issue = example.issue {
                Label(issue, systemImage: "exclamationmark.triangle").fontWeight(.medium)
            }
            if !example.excerpt.isEmpty {
                DisclosureGroup("Read the source", isExpanded: $expanded) {
                    Text(verbatim: example.excerpt).textSelection(.enabled).padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Button("Edit…", action: edit)
                Spacer()
                Button(example.forChecking ? "Back to Drafts" : "Test Only", action: holdOut)
                    .disabled(!example.forChecking && example.issue != nil)
                if example.approved {
                    Button("Undo Approval", action: approve)
                } else {
                    Button("Approve", action: approve).buttonStyle(.borderedProminent).disabled(example.issue != nil)
                }
            }
        }
    }
}

struct EditTrainingExample: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var s: TrainingStudio
    @State var example: TrainingExample
    @State private var issue = ""
    @State private var keepSource = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Teach with an example").font(.title2.bold())
            Text("Save to \(s.current.name). Check the answer and remove any private details.").foregroundStyle(.secondary)
            if example.sourceName == "From Chat" {
                Text("Only this question and answer are copied. Files and earlier messages stay in Chat.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if !example.excerpt.isEmpty {
                DisclosureGroup("Source · \(example.sourceLabel)") {
                    ScrollView { Text(verbatim: example.excerpt).textSelection(.enabled) }.frame(maxHeight: 100)
                }
                Toggle("Keep the original quote with this example", isOn: $keepSource)
            }
            Text("Question").font(.headline)
            TextField("What might someone ask?", text: $example.question, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder)
            Text("Answer").font(.headline)
            TextEditor(text: $example.answer).font(.body).frame(minHeight: 105, maxHeight: 175)
                .padding(6).scrollContentBackground(.hidden)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
            Text("Use a short, clear answer you’d like the model to give. Saving a draft leaves it out of training.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
            if let problem = example.issue { Label(problem, systemImage: "exclamationmark.triangle") }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save Draft") { save(false) }.disabled(!example.isUsable)
                Button("Save & Approve") { save(true) }.buttonStyle(.borderedProminent).disabled(!example.isUsable || example.issue != nil)
            }
        }.padding(24).frame(width: 550).interactiveDismissDisabled()
    }

    private func save(_ approval: Bool) {
        var copy = example
        copy.question = copy.question.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.answer = copy.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !keepSource { copy.excerpt = ""; copy.sourceName = "Edited by you"; copy.pageNumber = nil }
        copy.approved = approval
        copy.checkOnly = nil
        do { try s.put(copy); dismiss() }
        catch { issue = error.localizedDescription }
    }
}
