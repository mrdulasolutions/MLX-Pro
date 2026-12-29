import SwiftUI
import Charts

private struct TargetModel: View {
    @EnvironmentObject private var d: Workspace
    @ObservedObject var s: TrainingStudio

    var body: some View {
        if d.models.isEmpty {
            Button("Add Model…") { d.adding = true }.disabled(!d.idle)
        } else {
            Picker("Model", selection: Binding(get: { s.target.isEmpty ? d.selected : s.target }, set: { value in
                s.target = value
                s.result = nil
                s.comparison = .init()
                s.message = ""
            })) {
                ForEach(d.models) { model in
                    let disabled = d.needsMediaChat(model)
                    Text("\(model.title) · \(disabled ? "Media Chat only" : model.precision)").tag(model.id).disabled(disabled)
                }
            }.frame(maxWidth: 390, alignment: .leading).disabled(d.trainingLocked)
            if let model = d.trainingModel, d.needsMediaChat(model) {
                Text("This model needs media Chat. Choose a text model to train.").foregroundStyle(.secondary)
            }
        }
    }
}

private struct PauseServer: View {
    @EnvironmentObject private var d: Workspace
    @State private var confirm = false
    var body: some View {
        if d.online {
            Panel {
                Label("The model is busy", systemImage: "server.rack").font(.headline)
                Text(d.sharing.running
                     ? "Other people can use this server. Stopping it ends their access too."
                     : "Stop the \(d.job == .cluster ? "cluster" : "server") to make room on this Mac. Your saved chats stay in place.")
                Button(d.job == .cluster ? "Stop Cluster…" : "Stop Server…") { confirm = true }.disabled(d.chatBusy)
            }
            .confirmationDialog("Stop the model for everyone?", isPresented: $confirm, titleVisibility: .visible) {
                Button(d.job == .cluster ? "Stop Cluster" : "Stop Server") { d.stop() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Any requests still running will end. You can start again from Chat or Server.") }
        }
    }
}

struct TrainModel: View {
    @EnvironmentObject private var d: Workspace
    @ObservedObject var s: TrainingStudio
    @State private var confirm = false
    @State private var advanced = false
    private var source: String { s.input == .examples ? s.current.name : s.input == .sample ? "the sample" : d.dataFolder?.lastPathComponent ?? "No folder" }
    private var count: String { "\(s.approved) approved example\(s.approved == 1 ? "" : "s")" }
    private var ready: Bool {
        guard let model = d.trainingModel else { return false }
        return !d.needsMediaChat(model) && d.installed && d.idle && !d.chatBusy &&
            (1...10000).contains(d.steps) && (s.input == .examples ? s.approved > 0 && s.current.warning == nil : s.input == .sample || d.dataFolder != nil)
    }

    var body: some View {
        if d.job == .training {
            Blurb("Teaching \(d.trainingModel?.title ?? "your model")", "Leave MLX Pro open. You can stop this run and keep your examples.")
            Panel {
                Text(d.status).font(.headline)
                ProgressView(value: Double(d.loss.count), total: Double(d.steps))
                Text("\(s.lastSet) · \(d.steps) steps").foregroundStyle(.secondary)
            }
            if !d.loss.isEmpty { LossChart() }
        } else {
            Blurb("Train on this Mac", "Training saves a small add-on for the model you pick. You can still use the original.")
            PauseServer()
            Panel {
                Label("What to teach", systemImage: "books.vertical").font(.headline)
                if s.input == .examples {
                    HStack {
                        Text(verbatim: source).fontWeight(.medium)
                        Spacer()
                        Text(count).foregroundStyle(.secondary)
                        Button("Review") { s.go(.review) }
                    }
                    TrainingFiles(s: s)
                    if let warning = s.current.warning {
                        Label("Open Review. " + warning, systemImage: "exclamationmark.triangle")
                    } else if s.approved > 0 {
                        if s.approved < 8 {
                            Label("This is a small practice set. Add more varied examples before you rely on it.", systemImage: "lightbulb")
                        }
                        Text(s.current.checks.isEmpty
                             ? "No test questions yet. In Review, choose Test Only to check progress on a new question."
                             : "\(s.current.checks.count) for testing only. We keep the best result if it beats the original on this check.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if s.approved == 0 {
                        HStack {
                            Text("Approve an example first, or try the sample.")
                            Spacer()
                            Button("Add Info") { s.go(.add) }
                        }
                    } else if s.pending > 0 {
                        Text("\(s.pending) waiting for review. These will be left out.").foregroundStyle(.secondary)
                    }
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(s.input == .sample ? "Sample · Four examples" : source).fontWeight(.medium)
                            Text(s.input == .sample ? "Try a short run to see how training works." :
                                    "This uses the whole train.jsonl file. We check valid.jsonl if you have one.")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Use My Examples") { s.go(.review) }
                    }
                    if s.input == .folder {
                        Text(verbatim: d.dataFolder?.path ?? "").font(.caption).textSelection(.enabled)
                        Button("Remove Folder") { d.dataFolder = nil; s.input = .examples; d.trainingDefaults() }
                    }
                }
                HStack {
                    Button("Use Sample") { d.useExample() }
                    Button("Choose Folder…") { d.chooseTrainingFolder() }
                }
                Divider()
                Label("Which model should learn?", systemImage: "cpu").font(.headline)
                TargetModel(s: s)
                Text("Each run starts with the original model. You can use a different model to write the questions.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(d.steps) training step\(d.steps == 1 ? "" : "s")").font(.headline)
                        Text("The model practices one example at a time.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Start Training…") { confirm = true }.controlSize(.large)
                        .buttonStyle(.borderedProminent).disabled(!ready)
                }
                DisclosureGroup("Advanced settings", isExpanded: $advanced) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Stepper("Steps", value: $d.steps, in: 1...10000)
                            TextField("Steps", value: $d.steps, format: .number.grouping(.never)).labelsHidden().frame(width: 70)
                            Spacer()
                            Button("Reset") { d.trainingDefaults() }
                        }
                        HStack {
                            Picker("Layers", selection: $d.layers) {
                                ForEach([1, 2, 4, 8, 16, 32], id: \.self) { Text("\($0)").tag($0) }
                            }
                            Picker("Learning rate", selection: $d.learningRate) {
                                Text("1e-6").tag(0.000001)
                                Text("1e-5").tag(0.00001)
                                Text("5e-5").tag(0.00005)
                                Text("1e-4").tag(0.0001)
                            }
                        }
                        Text("Use 1 to 10,000 steps. More layers need more memory. A high learning rate can make answers worse.")
                        Text("\(d.trainingModel?.bits == nil ? "LoRA" : "QLoRA") · Rank 8 · Batch 1 · Up to 512 tokens per example")
                            .foregroundStyle(.secondary)
                        Link("MLX training guide ↗", destination: URL(string: "https://github.com/ml-explore/mlx-lm/blob/main/mlx_lm/LORA.md")!)
                    }.padding(.top, 12)
                }
            }.disabled(d.trainingLocked)
            .confirmationDialog("Train \(d.trainingModel?.title ?? "this model")?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Start Training") { d.train() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Use \(s.input == .examples ? count + " from " : "all training rows in ")\(source) for \(d.steps) steps. The model may repeat details from your examples. Only use information you have permission to use.")
            }
            Text("Use training to teach a pattern or a way to reply. A model can still get facts wrong. For exact details, attach the file in Chat.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct LossChart: View {
    @EnvironmentObject private var d: Workspace
    var body: some View {
        Panel {
            HStack {
                Text("Training loss").font(.headline)
                if let last = d.loss.last { Text(last.loss, format: .number.precision(.fractionLength(4))).monospacedDigit() }
                if let val = d.validation { Text("Validation \(val,specifier:"%.4f")") }
                Spacer()
                if d.job == .training { Text("\(d.rate,specifier:"%.1f") tok/s") }
            }
            Chart(d.loss) { p in
                LineMark(x: .value("Step", p.id), y: .value("Loss", p.loss)).foregroundStyle(Color.brass)
                if d.loss.count <= 40 { PointMark(x: .value("Step", p.id), y: .value("Loss", p.loss)).foregroundStyle(Color.brass) }
            }.chartYScale(domain: .automatic(includesZero: false)).frame(height: 125)
            Text("A lower number means the model fits the examples better. Test it on a new question too.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct TestTraining: View {
    @EnvironmentObject private var d: Workspace
    @ObservedObject var s: TrainingStudio
    @State private var replaceDraft = false
    private var versions: [URL] { d.adaptersForModel(d.trainingModel?.id ?? "") }
    private var active: URL? { versions.first { $0.path == s.result?.path } ?? versions.first }

    var body: some View {
        Blurb("Try a new question", "Ask both versions the same thing. Check the answers before you use the trained version.")
        AddOnRemovalNotice()
        PauseServer()
        Panel {
            TargetModel(s: s)
            if let version = active {
                HStack {
                    Picker("Saved add-on", selection: Binding(get: { active?.path ?? "" }, set: { path in
                        s.result = versions.first { $0.path == path }
                        s.comparison = .init()
                    })) {
                        ForEach(versions, id: \.path) { url in Text(verbatim: s.versionTitle(url)).tag(url.path) }
                    }.disabled(d.trainingLocked)
                    Spacer()
                    if let addOn = d.savedAddOns.first(where: { $0.id == version.path }) {
                        DeleteAddOnButton(addOn: addOn).id(addOn.id)
                    }
                }
                RunQualityView(url: version)
                if s.failedRuns.contains(version.path) {
                    Label("This add-on failed a reply check. Use the original model and review your examples.", systemImage: "exclamationmark.triangle")
                }
                if version.path == d.completed?.path {
                    Label("Saved · \(s.lastSet)" + (s.lastCount.map { " · \($0) example\($0 == 1 ? "" : "s")" } ?? ""), systemImage: "checkmark.circle")
                }
                TextField("Ask something you didn’t teach it", text: $s.question, axis: .vertical)
                    .lineLimit(2...5).textFieldStyle(.roundedBorder).disabled(d.trainingLocked)
                HStack {
                    if !s.material.sources.isEmpty {
                        FindSourceButton(sources: s.material.sources, initial: s.question)
                        Text("Search \(s.current.name) for the exact words.").foregroundStyle(.secondary)
                    } else {
                        Button("Add Info") { s.go(.add) }.disabled(d.trainingLocked)
                        Text("For a fact or a number, add the file and choose Find in Files.").foregroundStyle(.secondary)
                    }
                }.font(.callout)
                HStack {
                    Button("Compare Answers") { d.compare(version) }.buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(s.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !d.idle || d.chatBusy)
                    Button("Try in Chat") {
                        if !d.prompt.isEmpty || !d.filesToSend.isEmpty || d.saveFailed { replaceDraft = true }
                        else { d.useTrainedVersion(version) }
                    }.disabled(!d.idle || d.chatBusy || s.failedRuns.contains(version.path))
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([version]) }
                }.alert("Start a new chat?", isPresented: $replaceDraft) {
                    Button("Cancel", role: .cancel) {}
                    Button("Discard Draft & Open Chat", role: .destructive) { d.useTrainedVersion(version) }
                } message: { Text("Your unsent message or unsaved changes will be lost. Choose Cancel to keep them.") }
            } else {
                Text("No saved add-ons for this model yet. Pick a model you’ve trained or make a new version.")
                    .foregroundStyle(.secondary)
                Button("Go to Training") { d.trainingDefaults(); s.go(.train) }.disabled(d.trainingLocked)
            }
        }
        if !s.comparison.question.isEmpty && active != nil {
            Text(verbatim: s.comparison.question).font(.headline).textSelection(.enabled)
            HStack(alignment: .top, spacing: 14) {
                answer("Original", s.comparison.original, "original")
                answer("Trained", s.comparison.trained, "trained")
            }
        }
        if active?.path == d.completed?.path && d.completed != nil && !d.loss.isEmpty {
            DisclosureGroup("Training details") { LossChart().padding(.top, 12) }
        }
    }

    private func answer(_ name: String, _ text: String, _ id: String) -> some View {
        Panel {
            if s.comparison.failed.contains(id) {
                Text(name).font(.headline)
                Label(text.isEmpty ? "No answer came back." : "Stopped because the reply kept repeating.", systemImage: "exclamationmark.triangle")
            } else if text.isEmpty {
                Text(name).font(.headline)
                Text(d.job == .compare ? "Waiting for an answer…" : "No answer yet.").foregroundStyle(.secondary)
            } else {
                ReplyView(name: name, source: text, hitReplyLimit: s.comparison.limited.contains(id))
            }
        }.frame(maxWidth: .infinity)
    }
}
