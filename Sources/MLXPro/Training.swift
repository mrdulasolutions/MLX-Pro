import SwiftUI

struct TrainingView: View {
    @EnvironmentObject private var d: Workspace

    var body: some View {
        TrainingFlow(s: d.studio)
    }
}

private struct TrainingFlow: View {
    @EnvironmentObject private var d: Workspace
    @ObservedObject var s: TrainingStudio
    @State private var title = ""
    @State private var naming = false
    @State private var newSet = false
    @State private var removing = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                ForEach(Array(TrainingStage.allCases.enumerated()), id: \.element) { index, stage in
                    if index > 0 {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    Button {
                        if stage == .train && s.stage != .train && s.input == .examples { d.trainingDefaults() }
                        s.go(stage)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: stage.icon)
                            Text(stage.rawValue).fontWeight(s.stage == stage ? .semibold : .regular)
                        }.frame(maxWidth: .infinity).padding(.vertical, 8)
                            .foregroundStyle(s.stage == stage ? Color.brass : Color.primary)
                            .background(s.stage == stage ? Color.brass.opacity(0.11) : .clear, in: .rect(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(d.trainingLocked)
                        .accessibilityAddTraits(s.stage == stage ? .isSelected : [])
                }
            }.padding(.horizontal, 24).padding(.vertical, 12).frame(maxWidth: 980)
            Divider()
            PageBody {
                if s.stage == .add || s.stage == .review {
                    setBar.disabled(d.trainingLocked)
                    if let issue = s.loadError {
                        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                }
                if !s.message.isEmpty {
                    Label(s.message, systemImage: "info.circle").fixedSize(horizontal: false, vertical: true)
                }
                switch s.stage {
                case .add: AddTrainingInfo(s: s)
                case .review: ReviewExamples(s: s)
                case .train: TrainModel(s: s)
                case .test: TestTraining(s: s)
                }
            }.id(s.stage)
        }
        .sheet(item: $s.editor) { example in
            EditTrainingExample(s: s, example: example)
        }
        .alert(newSet ? "New set of examples" : "Rename this set", isPresented: $naming) {
            TextField("Set name", text: $title)
            Button("Cancel", role: .cancel) {}
            Button(newSet ? "Create" : "Rename") {
                do { try s.name(title, new: newSet) }
                catch { d.problem = error.localizedDescription }
            }
        }
        .alert("Delete \(s.current.name)?", isPresented: $removing) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Set", role: .destructive) {
                do { try s.removeCurrent() } catch { d.problem = error.localizedDescription }
            }
        } message: {
            Text("This removes the saved examples and source excerpts. Your original files, exports and trained versions stay in place.")
        }
    }

    private var setBar: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(s.sets) { set in
                    Button { s.select(set) } label: {
                        if set.id == s.current.id { Label(set.name, systemImage: "checkmark") }
                        else { Text(verbatim: set.name) }
                    }
                }
                Divider()
                Button("New Set…") { name(true) }
                Button("Rename…") { name(false) }
                Button("Delete Set…", role: .destructive) { removing = true }
            } label: {
                Label(s.current.name, systemImage: "folder").font(.headline).lineLimit(1)
            }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: 260)
            Text("\(s.pending) to check  ·  \(s.approved) approved" + (s.current.checks.isEmpty ? "" : "  ·  \(s.current.checks.count) test only"))
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button { name(true) } label: { Label("New Set", systemImage: "plus") }
        }
    }

    private func name(_ create: Bool) {
        newSet = create
        title = create ? "" : s.current.name
        naming = true
    }
}

private struct AddTrainingInfo: View {
    @ObservedObject var s: TrainingStudio
    @EnvironmentObject private var d: Workspace
    @State private var dropping = false
    @State private var confirmLarge = false
    @State private var parts = 0
    @State private var clear = false

    var body: some View {
        Blurb("What should your model learn?",
              "Add notes or files. Your model will write questions and use your own words for the answers.")
        Panel {
            HStack {
                Text("Your info").font(.headline)
                Spacer()
                if !s.material.sources.isEmpty {
                    Button("Clear") { clear = true }.buttonStyle(.link)
                }
                if !d.collections.isEmpty {
                    Menu("From Knowledge") {
                        ForEach(d.collections) { group in
                            Menu(group.name) {
                                ForEach(group.files) { file in
                                    Button(file.name) { d.copyToTraining(file, collection: group.id) }
                                }
                            }.disabled(group.files.isEmpty)
                        }
                    }.fixedSize().disabled(d.knowledgeBusy)
                }
                Button { chooseFiles() } label: {
                    Label("Add Files…", systemImage: "paperclip")
                }
            }.disabled(s.busy)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $s.material.notes).font(.body).scrollContentBackground(.hidden)
                    .frame(minHeight: 100, maxHeight: 175).disabled(s.busy)
                if s.material.notes.isEmpty {
                    Text("Paste a few facts, a policy or a guide here. You can also drop a file.")
                        .foregroundStyle(.secondary).padding(.horizontal, 6).allowsHitTesting(false)
                }
            }.padding(10).background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(dropping ? Color.brass : .secondary.opacity(0.25)))
            if s.reading {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(s.readProgress).lineLimit(2)
                    Spacer()
                    Button(s.cancellingRead ? "Stopping…" : "Stop") { s.stopReading() }.disabled(s.cancellingRead)
                }
            }
            TrainingFiles(s: s)
            if !s.material.sources.isEmpty {
                HStack {
                    FindSourceButton(sources: s.material.sources)
                    Text("Find a fact or a number without training.").foregroundStyle(.secondary)
                }
            }
            Text("Use text, PDF, Word (.docx) or RTF. We can read scans on this Mac. Remove private details first.")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            Divider()
            if s.drafting {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text(d.online ? "Making drafts · Part \(min(s.draftProgress + 1, s.draftTotal)) of \(s.draftTotal)" : "Starting your model…")
                            .font(.headline)
                        Spacer()
                        Button("Stop Making Drafts") { s.cancelDrafting() }
                    }
                    ProgressView(value: Double(s.draftProgress), total: Double(max(1, s.draftTotal)))
                }
            } else {
                HStack {
                    if d.job == .cluster {
                        Label("Stop the cluster first. Your notes stay on one Mac.", systemImage: "lock")
                        Spacer()
                        Button("Open Cluster") { d.page = .cluster }
                    } else if d.online {
                        Label("Using \(d.model?.title ?? "your model") on this Mac", systemImage: "desktopcomputer")
                            .fontWeight(.medium)
                        if !d.adapter.isEmpty { Text("With add-on").foregroundStyle(.secondary) }
                        Spacer()
                    } else {
                        ChooseModel(adapters: true, forServer: true)
                            .disabled(!d.prompt.isEmpty || !d.filesToSend.isEmpty || d.saveFailed || s.reading)
                    }
                }
                if !d.online, let issue = d.serverHint {
                    Text(issue).foregroundStyle(.secondary)
                } else if !d.online && (!d.prompt.isEmpty || !d.filesToSend.isEmpty || d.saveFailed) {
                    Text("Finish your draft in Chat before switching models.").foregroundStyle(.secondary)
                }
                DisclosureGroup("Draft options") {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("What should the questions focus on? (optional)", text: $s.material.goal)
                            .textFieldStyle(.roundedBorder)
                        Stepper("Up to \(s.material.count) examples per part", value: $s.material.count, in: 1...5)
                            .fixedSize()
                        Text("Long files are split into short parts. We use up to one answer per sentence.")
                            .font(.callout).foregroundStyle(.secondary)
                    }.padding(.top, 10)
                }.disabled(s.reading)
                HStack {
                    Button("Write an Example…") { s.editor = TrainingExample(sourceName: "Written by you") }
                        .disabled(s.busy || s.loadError != nil)
                    Spacer()
                    Button(d.online ? "Make Drafts" : "Start Model & Make Drafts") {
                        parts = s.material.sources.reduce(0) { $0 + $1.pieces.count }
                        if parts > 120 {
                            s.message = "Your info has \(parts) parts. Pick a shorter section or use fewer files. The limit is 120 parts at once."
                        } else if parts > 8 { confirmLarge = true } else { s.draft(using: d) }
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(s.material.sources.isEmpty || s.loadError != nil || s.busy || d.chatBusy ||
                                  !(d.canServe || (d.online && d.job == .local)))
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !s.busy else { return false }
            Task { await s.read(urls) }
            return true
        } isTargeted: { dropping = $0 && !s.busy }
        .alert("Make drafts from all \(parts) parts?", isPresented: $confirmLarge) {
            Button("Cancel", role: .cancel) {}
            Button("Make Drafts") { s.draft(using: d) }
        } message: { Text("This may take a while. You can stop at any time and keep the drafts made so far.") }
        .alert("Clear notes and files?", isPresented: $clear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) { s.material = DraftMaterial() }
        } message: { Text("This clears your input. Saved examples can still be used for training. To remove a file and its examples, choose Remove File instead.") }
        Label("Examples and source excerpts stay on this Mac. Notes and file choices clear when you quit.",
              systemImage: "lock").foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
        if !s.busy {
            HStack {
                Text("Already have examples?").fontWeight(.medium)
                Button("Choose Folder…") { d.chooseTrainingFolder() }
                Button("Use Sample") { d.useExample() }
            }
        }
    }

    private func chooseFiles() {
        let dialog = NSOpenPanel()
        dialog.title = "Choose files for training examples"
        dialog.allowsMultipleSelection = true
        dialog.allowedContentTypes = FileKind.document.types
        if dialog.runModal() == .OK {
            let urls = dialog.urls
            Task { await s.read(urls) }
        }
    }
}

extension Workspace {
    func chooseTrainingFolder() {
        if let folder = browse("Choose a folder with train.jsonl") {
            dataFolder = folder
            studio.go(.train)
            studio.input = .folder
            trainingDefaults()
        }
    }
}
