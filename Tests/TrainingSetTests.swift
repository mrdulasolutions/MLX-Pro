// swiftc -parse-as-library Sources/MLXPro/{TextQuality,TrainingSet}.swift Tests/TrainingSetTests.swift -o .build/TrainingSetTests
import Foundation

@main
struct TrainingSetTests {
    struct Failure: Error { let reason: String }

    static func check(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    static func rejects(_ reason: String, _ run: () throws -> Void) throws {
        do { try run() } catch { return }
        throw Failure(reason: "Expected rejection of \(reason)")
    }

    static func mode(_ file: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
    }

    static func main() throws {
        let files = FileManager.default
        let temp = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: temp) }
        let root = temp.appendingPathComponent("Sets")
        let store = TrainingSetStore(root: root)
        try check(try store.load().isEmpty, "fresh library")
        try check(try mode(root) == 0o700, "private library")

        var set = TrainingSet(name: "../Notes", updated: Date(timeIntervalSince1970: 100))
        let example = TrainingExample(question: "What time?", answer: "After “tea”.\nAt 4 ☕️",
                                      sourceName: "Private.txt", excerpt: "Private notes", approved: true)
        let draft = TrainingExample(question: "Draft", answer: "Never include this.")
        let duplicate = TrainingExample(question: " \nWhat time?\t", answer: example.answer)
        let blank = TrainingExample(question: " ", answer: "Yes")
        try check(!blank.isUsable && !TrainingExample(question: "A", answer: "\n\t").isUsable, "empty fields")
        try check(set.add([example, draft, duplicate, blank]) == 2, "filter duplicates and blanks")
        try check(set.add([draft, duplicate]) == 0, "filter existing examples")
        try check(set.approved == [example], "approved subset")
        var revised = example
        revised.answer += "!"
        try check(!revised.approved, "approval cleared after an edit")
        try check(set.add([revised]) == 0, "reject reused ID")
        revised.approved = true
        try check(revised.approved, "explicit approval after an edit")
        try store.save(set)
        let file = root.appendingPathComponent(set.id.uuidString + ".json")
        try check(try mode(file) == 0o600, "private set")
        let empty = TrainingSet(updated: Date(timeIntervalSince1970: 200))
        try store.save(empty)
        try check(try TrainingSetStore(root: root).load() == [empty, set], "reopen newest first")
        set.name = "Revised"
        set.updated = Date(timeIntervalSince1970: 300)
        try store.save(set)
        try check(try store.load() == [set, empty], "replace and sort")
        try store.remove(empty.id)
        try check(try store.load() == [set], "remove only one set")
        try rejects("blank name") { try store.save(TrainingSet(name: "   ")) }
        try rejects("empty example") { try store.save(TrainingSet(examples: [blank])) }
        try rejects("duplicate edit") { try store.save(TrainingSet(examples: [example, duplicate])) }
        print("PASS private saves, edits, approval reset, sorting, deletion and duplicate checks")

        let parent = temp.appendingPathComponent("Exports")
        try rejects("no approvals") { _ = try store.export(TrainingSet(examples: [draft]), to: parent) }
        try files.createDirectory(at: parent, withIntermediateDirectories: false)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
        let previousMode = try mode(parent)
        let original = parent.appendingPathComponent("train.jsonl")
        try Data("keep me".utf8).write(to: original)
        set.name = "../../Notes"
        let folder = try store.export(set, to: parent)
        let train = folder.appendingPathComponent("train.jsonl")
        try check(try mode(parent) == previousMode && Data(contentsOf: original) == Data("keep me".utf8),
                  "keep the export parent and any prior training files unchanged")
        try check(folder.deletingLastPathComponent().path == parent.path, "safe folder name")
        try check(try mode(folder) == 0o700 && mode(train) == 0o600, "private export")
        try check(try files.contentsOfDirectory(atPath: folder.path) == ["train.jsonl"], "single train split")
        let first = try Data(contentsOf: train)
        try check(first.last == 10 && first.filter { $0 == 10 }.count == 1, "one line per approved example")
        let row = try JSONDecoder().decode([String: [[String: String]]].self, from: first)
        try check(row == ["messages": [["role": "user", "content": example.question],
                                       ["role": "assistant", "content": example.answer]]],
                  "exact chat format without excerpts or source names")
        set.examples[1].approved = true
        let next = try store.export(set, to: parent)
        let newData = try Data(contentsOf: next.appendingPathComponent("train.jsonl"))
        try check(try next != folder && Data(contentsOf: train) == first, "independent snapshots")
        try check(newData.filter { $0 == 10 }.count == 2, "second approved example exported")
        print("PASS private, separate, approved-only MLX JSONL exports")

        var heldOut = TrainingExample(question: "When do we leave?", answer: "After tea.", checkOnly: true)
        var split = TrainingSet(examples: [example, heldOut])
        try check(try store.trainingData(split) == first, "test-only examples stay out of training exports")
        let payload = try store.trainingData(split, includeChecks: true)
        let fields = try JSONSerialization.jsonObject(with: payload) as! [String: [Any]]
        try check(fields["train"]?.count == 1 && fields["valid"]?.count == 1, "separate validation")
        heldOut.question = example.question
        try check(!heldOut.forChecking, "editing clears test status")
        heldOut.checkOnly = true
        split.examples[1] = heldOut
        try rejects("overlapping questions") { _ = try store.trainingData(split, includeChecks: true) }
        split.examples[1].answer = "U013401L257830B203451X630907J80941ABC"
        split.examples[1].question = "What code?"
        split.examples[1].approved = true
        try store.save(split)
        try rejects("suspect old answer") { _ = try store.trainingData(split) }
        split.examples[1].approved = false
        try check(try store.trainingData(split) == first, "recover after moving bad answer to drafts")
        print("PASS validation, overlap and legacy data checks")

        let broken = Data("{broken".utf8)
        try broken.write(to: file)
        try rejects("corrupt data") { _ = try store.load() }
        try rejects("overwriting corrupt data") { try store.save(set) }
        try check(try Data(contentsOf: file) == broken, "corrupt data preserved")
        try JSONEncoder().encode(empty).write(to: file)
        try rejects("different set ID") { try store.save(set) }
        try files.removeItem(at: file)
        try files.createSymbolicLink(at: file, withDestinationURL: train)
        try rejects("symlink to export") { try store.save(set) }
        try check(try Data(contentsOf: train) == first, "export untouched")
        let linked = temp.appendingPathComponent("Linked")
        try files.createSymbolicLink(at: linked, withDestinationURL: root)
        try rejects("symlink to set directory") { try TrainingSetStore(root: linked).save(empty) }
        try rejects("unsafe set permissions") { _ = try TrainingSetStore(root: parent).load() }
        print("PASS damaged, mismatched and linked files stay untouched")
    }
}
