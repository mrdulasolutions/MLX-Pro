import Foundation

struct TrainingExample: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var question = "" { didSet { if oldValue != question { approved = false; checkOnly = nil } } }
    var answer = "" { didSet { if oldValue != answer { approved = false; checkOnly = nil } } }
    var sourceName = ""
    var excerpt = ""
    var approved = false
    var fileID: UUID?
    var pageNumber: Int?
    var checkOnly: Bool?
    var forChecking: Bool { checkOnly == true }
    var issue: String? { TextQuality.issue(answer) ?? TextQuality.issue(question) }

    var row: [String: [[String: String]]] {
        ["messages": [["role": "user", "content": question], ["role": "assistant", "content": answer]]]
    }

    var sourceLabel: String {
        guard let pageNumber else { return sourceName }
        return "\(sourceName) · Page \(pageNumber)"
    }

    // Keep case and internal spaces intact for examples that teach code.
    fileprivate var pair: [String] {
        [question, answer].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    var isUsable: Bool {
        pair.allSatisfy { !$0.isEmpty && !$0.contains("\0") }
    }
}

struct TrainingSet: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name = "My examples"
    var examples: [TrainingExample] = []
    // Keep the name in this private set, out of the model folder and exported pairs.
    var savedRuns: [String]?
    var updated = Date()

    var approved: [TrainingExample] { examples.filter { $0.approved && !$0.forChecking && $0.isUsable } }
    var checks: [TrainingExample] { examples.filter { $0.forChecking && $0.isUsable } }
    var warning: String? {
        var questions = Set<String>()
        for example in examples where example.approved || example.forChecking {
            if let issue = example.issue { return issue }
            let key = example.question.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !questions.insert(key).inserted { return "The same question appears twice. Edit one or move it back to drafts." }
        }
        return nil
    }

    @discardableResult
    mutating func add(_ items: [TrainingExample]) -> Int {
        var ids = Set(examples.map(\.id))
        var pairs = Set(examples.map(\.pair))
        let before = examples.count
        for item in items where item.isUsable && !ids.contains(item.id) {
            guard pairs.insert(item.pair).inserted else { continue }
            ids.insert(item.id)
            examples.append(item)
        }
        return examples.count - before
    }

    fileprivate func check() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SetIssue("Give this set a name.")
        }
        guard examples.allSatisfy(\.isUsable) else {
            throw SetIssue("Give each example a question and an answer.")
        }
        guard Set(examples.map(\.id)).count == examples.count,
              Set(examples.map(\.pair)).count == examples.count else {
            throw SetIssue("This set has the same example twice. Edit or remove one copy.")
        }
    }
}

private struct SetIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Each set has its own private file. Only questions and answers go to MLX.
struct TrainingSetStore: Sendable {
    let root: URL
    private var files: FileManager { .default }
    private var privateFolder: [FileAttributeKey: Any] { [.posixPermissions: 0o700] }

    private func file(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString + ".json")
    }

    private func prepare() throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: privateFolder)
        let info = try files.attributesOfItem(atPath: root.path)
        guard info[.type] as? FileAttributeType == .typeDirectory,
              info[.ownerAccountID] as? Int == Int(getuid()),
              info[.posixPermissions] as? Int == 0o700 else {
            throw SetIssue("Keep your training sets in a private folder only you can open.")
        }
    }

    private func read(_ url: URL) throws -> TrainingSet {
        let info = try files.attributesOfItem(atPath: url.path)
        guard info[.type] as? FileAttributeType == .typeRegular,
              info[.ownerAccountID] as? Int == Int(getuid()),
              info[.posixPermissions] as? Int == 0o600 else {
            throw SetIssue("Check that only you can read and write \(url.lastPathComponent).")
        }
        let data = try Data(contentsOf: url)
        guard let set = try? JSONDecoder().decode(TrainingSet.self, from: data),
              file(set.id).lastPathComponent == url.lastPathComponent,
              (try? set.check()) != nil else {
            throw SetIssue("Can’t read \(url.lastPathComponent). Your file is still in place.")
        }
        return set
    }

    func load() throws -> [TrainingSet] {
        try prepare()
        let urls = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return try urls.filter { $0.pathExtension == "json" }.map(read).sorted {
            $0.updated == $1.updated ? $0.id.uuidString < $1.id.uuidString : $0.updated > $1.updated
        }
    }

    func save(_ set: TrainingSet) throws {
        try set.check()
        try prepare()
        let url = file(set.id)
        let exists = files.fileExists(atPath: url.path)
        // Never replace a set we cannot open, even if the app has an older copy in memory.
        if exists { _ = try read(url) }
        let stage = root.appendingPathComponent(".\(UUID().uuidString).tmp")
        try JSONEncoder().encode(set).write(to: stage, options: .withoutOverwriting)
        defer { try? files.removeItem(at: stage) }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stage.path)
        if exists {
            _ = try files.replaceItemAt(url, withItemAt: stage, options: .usingNewMetadataOnly)
        } else {
            try files.moveItem(at: stage, to: url)
        }
    }

    func remove(_ id: UUID) throws {
        try prepare()
        let url = file(id)
        _ = try read(url)
        try files.removeItem(at: url)
    }

    func trainingData(_ set: TrainingSet, includeChecks: Bool = false) throws -> Data {
        try set.check()
        if let warning = set.warning { throw SetIssue(warning) }
        let approved = set.approved
        guard !approved.isEmpty else {
            throw SetIssue("Approve at least one example first.")
        }
        var lines = Data()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if includeChecks {
            return try encoder.encode(["train": approved.map(\.row), "valid": set.checks.map(\.row)])
        }
        for example in approved {
            lines.append(try encoder.encode(example.row))
            lines.append(0x0A)
        }
        return lines
    }

    func export(_ set: TrainingSet, to parent: URL) throws -> URL {
        let lines = try trainingData(set)
        try files.createDirectory(at: parent, withIntermediateDirectories: true, attributes: privateFolder)
        // A user-supplied name never becomes part of a path. Repeated exports are independent.
        let folder = parent.appendingPathComponent("MLX Pro Examples \(UUID().uuidString.prefix(8))", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: privateFolder)
        let file = folder.appendingPathComponent("train.jsonl")
        do {
            try lines.write(to: file, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return folder
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }
}
