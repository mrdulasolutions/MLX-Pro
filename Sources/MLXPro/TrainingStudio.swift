import SwiftUI

enum TrainingStage: String, CaseIterable, Identifiable {
    case add = "Add info", review = "Review", train = "Train", test = "Try it"
    var id: Self { self }
    var icon: String {
        switch self {
        case .add: "doc.badge.plus"
        case .review: "checklist"
        case .train: "graduationcap"
        case .test: "text.bubble"
        }
    }
}

struct TrainingSource: Identifiable, Sendable {
    var id = UUID()
    var name: String
    var text: String
    var pdf: PDFReport?

    var pieces: [(page: Int?, text: String)] {
        guard pdf != nil else { return TrainingGenerator.chunks(text).map { (nil, $0) } }
        return text.components(separatedBy: "\u{c}").enumerated().flatMap { index, page in
            TrainingGenerator.documentChunks(page).map { (index + 1, $0) }
        }
    }
}

struct DraftMaterial {
    var notes = ""
    var files: [TrainingSource] = []
    var goal = ""
    var count = 2
    var sources: [TrainingSource] {
        let input = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return (input.isEmpty ? [] : [.init(name: "Pasted notes", text: input)]) + files
    }
}

@MainActor
final class TrainingStudio: ObservableObject {
    enum Input { case examples, sample, folder }
    struct Comparison {
        var question = ""
        var original = ""
        var trained = ""
        var limited = Set<String>()
        var failed = Set<String>()
    }
    let root: URL
    let store: TrainingSetStore
    @Published var sets: [TrainingSet] = []
    @Published private(set) var current = TrainingSet()
    @Published var stage: TrainingStage = .add
    @Published var input: Input = .examples
    @Published var material = DraftMaterial()
    @Published var editor: TrainingExample?
    @Published var message = ""
    @Published var loadError: String?
    @Published private(set) var reading = false
    @Published private(set) var readProgress = ""
    @Published private(set) var cancellingRead = false
    @Published private(set) var drafting = false
    @Published private(set) var draftProgress = 0
    @Published private(set) var draftTotal = 0
    @Published var target = ""
    @Published var result: URL?
    @Published var question = ""
    @Published var comparison = Comparison()
    @Published var lastCount: Int?
    @Published var lastModel = ""
    @Published var lastSet = ""
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var scratch: [UUID: DraftMaterial] = [:]
    var busy: Bool { reading || drafting }
    var approved: Int { current.approved.count }
    var suggestedSteps: Int { min(10_000, max(1, approved * (approved <= 16 ? 4 : 2))) }
    var pending: Int { current.examples.count - approved - current.checks.count }
    @Published var failedRuns: Set<String> = []

    init(root: URL) {
        self.root = root
        store = TrainingSetStore(root: root.appendingPathComponent("Training Sets", isDirectory: true))
        do {
            sets = try store.load()
            if let first = sets.first {
                current = first
                if !first.examples.isEmpty { stage = .review }
            }
        } catch { loadError = error.localizedDescription }
    }

    func go(_ next: TrainingStage) {
        if next == .add || next == .review { input = .examples }
        stage = next
        message = ""
    }

    // Raw notes and file contents stay in memory, separate for each set.
    func select(_ next: TrainingSet) {
        guard !busy else { return }
        scratch[current.id] = material
        current = next
        material = scratch.removeValue(forKey: next.id) ?? DraftMaterial()
        go(next.examples.isEmpty ? .add : .review)
    }

    private func save(_ value: TrainingSet) throws {
        if let loadError { throw ChatFailure(loadError) }
        var value = value
        value.updated = Date()
        try store.save(value)
        sets.removeAll { $0.id == value.id }
        sets.insert(value, at: 0)
        if value.id == current.id { current = value }
    }

    func name(_ text: String, new: Bool) throws {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(title.count),
              !sets.contains(where: { (new || $0.id != current.id) && $0.name.caseInsensitiveCompare(title) == .orderedSame })
        else { throw ChatFailure("Choose a different name with up to 80 characters.") }
        if new && !sets.contains(where: { $0.id == current.id }) && !material.sources.isEmpty {
            guard title.caseInsensitiveCompare(current.name) != .orderedSame else {
                throw ChatFailure("Pick another name. Your current notes use this name.")
            }
            try save(current)
        }
        var next = new ? TrainingSet() : current
        next.name = title
        try save(next)
        if new { select(next) }
    }

    func removeCurrent() throws {
        let id = current.id
        if sets.contains(where: { $0.id == id }) { try store.remove(id) }
        sets.removeAll { $0.id == id }
        select(sets.first ?? TrainingSet())
        scratch.removeValue(forKey: id)
    }

    func put(_ example: TrainingExample) throws {
        var next = current
        if let index = next.examples.firstIndex(where: { $0.id == example.id }) {
            next.examples[index] = example
        } else if next.add([example]) == 0 {
            throw ChatFailure("Check that both fields are filled in and the example is new.")
        }
        try save(next)
        go(.review)
    }

    func removeExample(_ id: UUID) throws {
        var next = current
        next.examples.removeAll { $0.id == id }
        try save(next)
        message = ""
    }

    var filesInSet: [TrainingFile] {
        TrainingFile.list(for: current, attached: material.files)
    }

    func removeFile(_ file: TrainingFile) throws {
        guard !busy, current.id == file.setID,
              let live = filesInSet.first(where: { $0.id == file.id }),
              live.examples == file.examples else {
            throw ChatFailure("The file list changed. Check the examples and try again.")
        }
        if !live.examples.isEmpty {
            var next = current
            let ids = Set(live.examples.map(\.id))
            next.examples.removeAll { ids.contains($0.id) }
            try save(next)
        }
        material.files.removeAll { $0.id == live.attachment?.id }
        message = "Removed \(live.name) from this set. Your original file is safe."
    }

    func stopReading() { if reading { cancellingRead = true } }

    func read(_ urls: [URL]) async {
        guard !busy, !urls.isEmpty else { return }
        guard urls.count + material.files.count <= 12 else { message = "Add up to 12 documents at once."; return }
        reading = true
        defer { reading = false; cancellingRead = false; readProgress = "" }
        var problems: [String] = []
        for url in urls {
            do {
                guard !cancellingRead else { throw CancellationError() }
                readProgress = "Reading \(url.lastPathComponent)…"
                guard try FileKind.identify(url) == .document else { throw ChatFailure("Choose a text document.") }
                let file = try await ChatAttachment.prepare(url, runtime: Workspace.runtime,
                                                           python: Workspace.python, textByteLimit: 240_000) { page, total in
                    guard !self.cancellingRead else { throw CancellationError() }
                    self.readProgress = "Reading \(url.lastPathComponent) · Page \(page) of \(total)"
                }
                guard !cancellingRead else { throw CancellationError() }
                if !material.files.contains(where: { $0.text == file.text }) {
                    material.files.append(TrainingSource(name: file.name, text: file.text, pdf: file.pdf))
                } else { problems.append("\(url.lastPathComponent) is already here.") }
            } catch is CancellationError {
                problems.append("Stopped. Files that finished loading are still here.")
                break
            } catch { problems.append("\(url.lastPathComponent) — \(error.localizedDescription)") }
        }
        message = problems.joined(separator: "\n")
    }

    func reviewPDF(_ id: UUID, text: String) throws {
        guard !busy, let i = material.files.firstIndex(where: { $0.id == id }), let report = material.files[i].pdf,
              !current.examples.contains(where: { $0.fileID == id }) else {
            throw ChatFailure("Only files without saved examples can be changed.")
        }
        material.files[i].pdf = try report.checked(text, limit: 240_000)
        material.files[i].text = text
        message = ""
    }

    func draft(using desk: Workspace) {
        guard !busy, !desk.chatBusy, loadError == nil, !material.sources.isEmpty else { return }
        if let file = material.files.first(where: { $0.pdf?.needsReview == true }) {
            message = "Choose Check Text for \(file.name) before making examples."
            return
        }
        if failedRuns.contains(desk.adapter) {
            message = "This add-on gave a broken reply. Stop the server and choose Original model before making drafts."
            return
        }
        guard desk.job == .local && desk.online || desk.canServe else {
            message = "Use a text model on this Mac. Stop the cluster or other task first."
            return
        }
        guard material.notes.utf8.count <= 240_000 && material.goal.utf8.count <= 1024 else {
            message = "Use up to 240 KB of notes and a short goal of up to 1 KB."
            return
        }
        let pieces = material.sources.flatMap { source in
            let id = material.files.contains { $0.id == source.id } ? source.id : nil
            return source.pieces.map { (name: source.name, fileID: id, page: $0.page, text: $0.text) }
        }
        guard !pieces.isEmpty, pieces.count <= 120 else {
            message = "Pick a shorter section to work on. Use up to 120 parts at a time."
            return
        }
        if desk.idle {
            desk.start()
            guard desk.job == .local else { return }
        }
        let id = UUID(), goal = material.goal, count = material.count
        generation = id
        draftTotal = pieces.count
        draftProgress = 0
        drafting = true
        message = ""
        task = Task { [weak self, weak desk] in
            guard let self, let desk else { return }
            defer {
                if generation == id { drafting = false; task = nil }
            }
            while !desk.online && desk.job == .local && !desk.stopping {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard generation == id, desk.online, desk.job == .local else { return }
            let key = desk.key, model = desk.servingName
            var added = 0, failures = 0, duplicates = 0
            var firstError = ""
            for part in pieces {
                guard generation == id, !Task.isCancelled, desk.job == .local, desk.online, desk.key == key else { return }
                let drafts: [TrainingDraft]
                do {
                    drafts = try await TrainingGenerator.generate(excerpt: part.text, goal: goal, count: count,
                                                                   port: desk.port, model: model, key: key)
                } catch {
                    guard generation == id, !Task.isCancelled else { return }
                    failures += 1
                    draftProgress += 1
                    if firstError.isEmpty { firstError = error.localizedDescription }
                    if failures == 3 && added == 0 { break }
                    continue
                }
                guard generation == id, !Task.isCancelled, desk.key == key, desk.job == .local else { return }
                var next = current
                let new = next.add(drafts.map {
                    TrainingExample(question: $0.question, answer: $0.answer, sourceName: part.name,
                                    excerpt: $0.answer, fileID: part.fileID, pageNumber: part.page)
                })
                duplicates += drafts.count - new
                if new > 0 {
                    do { try save(next) }
                    catch { message = error.localizedDescription; return }
                    added += new
                }
                draftProgress += 1
            }
            if added > 0 {
                go(.review)
                message = "Made \(added) new draft\(added == 1 ? "" : "s"). Check each answer against your info."
            } else {
                message = "No new examples. \(duplicates > 0 ? "We skipped repeated examples." : firstError) Try a shorter passage or write an example."
            }
            if failures > 0 && pieces.count > 1 {
                message += " \(failures + pieces.count - draftProgress) of \(pieces.count) parts could not be used."
            }
        }
    }

    func cancelDrafting() {
        guard drafting else { return }
        generation = UUID()
        task?.cancel()
        task = nil
        drafting = false
        message = "Stopped. Any drafts already saved are in Review."
    }

    func prepareTraining(folder: URL?, model: Model) throws -> (path: String, data: Data?) {
        let data: Data?, path: String
        switch input {
        case .examples:
            data = try store.trainingData(current, includeChecks: true)
            path = ":reviewed:"
            lastSet = current.name
        case .sample:
            data = try Data(contentsOf: Workspace.runtime.appendingPathComponent("example.jsonl"))
            path = "-"
            lastSet = "Sample"
        case .folder:
            guard let folder else { throw ChatFailure("Choose a folder with training examples.") }
            data = nil
            path = folder.path
            lastSet = folder.lastPathComponent
        }
        target = model.id
        lastModel = model.id
        result = nil
        lastCount = nil
        comparison = Comparison()
        question = ""
        message = ""
        return (path, data)
    }

    func trained(path: String, count: Int?) {
        let version = URL(fileURLWithPath: path)
        result = version
        lastCount = count
        go(.test)
        if input == .examples {
            var next = current
            next.savedRuns = (next.savedRuns ?? []) + [version.lastPathComponent]
            do { try save(next) }
            catch { message = "Your add-on was saved, but we couldn’t link it to this set. \(error.localizedDescription)" }
        }
    }

    func versionTitle(_ url: URL) -> String {
        for set in sets {
            if let index = set.savedRuns?.firstIndex(of: url.lastPathComponent) {
                return "\(set.name) · Run \(index + 1)"
            }
        }
        return url.lastPathComponent
    }

    func finishTraining(stopped: Bool, saved: Bool) {
        if !saved {
            message = stopped ? "Training stopped. Your examples are safe." : "Check the examples and settings, then try again."
        }
    }

    func receiveComparison(_ event: [String: Any]) {
        guard let name = event["version"] as? String, let text = event["answer"] as? String else { return }
        if name == "original" { comparison.original = text }
        if name == "trained" { comparison.trained = text }
        if event["limited"] as? Bool == true { comparison.limited.insert(name) }
        if let reason = event["reason"] as? String, reason == "loop" || reason == "empty" {
            comparison.failed.insert(name)
            if name == "trained", let result { failedRuns.insert(result.path) }
        }
    }
}

extension Workspace {
    var trainingModel: Model? {
        studio.target.isEmpty ? model : models.first { $0.id == studio.target }
    }
    var trainingLocked: Bool { job == .training || job == .compare || studio.busy }

    func trainingDefaults() {
        let guided = studio.input == .examples
        steps = guided ? studio.suggestedSteps : studio.input == .sample ? 5 : 50
        layers = guided ? 4 : 2
        learningRate = 0.00001
    }

    func train() {
        guard idle, installed, !chatBusy, !studio.busy, let base = trainingModel,
              !needsMediaChat(base), (1...10000).contains(steps) else { return }
        do {
            let data = try studio.prepareTraining(folder: dataFolder, model: base)
            loss = []; validation = nil; completed = nil; rate = 0
            run(.training, ["train", base.id, data.path, String(steps), String(layers), String(learningRate)],
                "Checking your examples…", input: data.data)
            if job != .training { studio.finishTraining(stopped: false, saved: false) }
        } catch { problem = error.localizedDescription }
    }

    func compare(_ version: URL) {
        let prompt = studio.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard idle, !chatBusy, !studio.busy, let base = trainingModel,
              adaptersForModel(base.id).contains(version), !prompt.isEmpty else { return }
        guard let input = try? JSONEncoder().encode(["question": prompt]) else { return }
        studio.target = base.id
        studio.result = version
        studio.message = ""
        studio.comparison = .init(question: prompt)
        run(.compare, ["compare", base.id, version.path], "Getting both answers…", input: input)
    }

    func useTrainedVersion(_ version: URL) {
        guard idle, !chatBusy, let base = trainingModel, adaptersForModel(base.id).contains(version),
              !studio.failedRuns.contains(version.path) else { return }
        selected = base.id
        adapter = version.path
        newChat()
        page = .chat
    }

    func teach(_ answer: Turn) {
        guard !trainingLocked, answer.documentReply?.isExcerpt != true, !answer.repeating, !answer.hitReplyLimit, let position = turns.firstIndex(where: { $0.id == answer.id }), position > 0,
              answer.role == "assistant", turns[position - 1].role == "user" else { return }
        let pair = TrainingExample(question: turns[position - 1].text, answer: answer.text, sourceName: "From Chat")
        studio.go(.review)
        page = .train
        studio.editor = pair
    }
}
