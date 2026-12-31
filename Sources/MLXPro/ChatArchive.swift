import Foundation
import SQLite3

struct ChatProject: Identifiable {
    let id: UUID
    let name: String
}

struct ChatSummary: Identifiable {
    let id: UUID
    var title: String
    var project: UUID?
    let model: String
    let modelName: String
    let adapter: String
    var updated: Date
}

struct ChatFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The sidebar reads only metadata. Each committed transcript, including the
/// exact attachment inputs used in that conversation, is one atomic record.
final class ChatArchive {
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("History.sqlite")
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            throw ChatFailure("Unable to open chat history. Check Application Support permissions.")
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        sqlite3_busy_timeout(db, 700)
        let schema = """
        PRAGMA foreign_keys=ON;
        PRAGMA secure_delete=ON;
        CREATE TABLE IF NOT EXISTS projects (id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE);
        CREATE TABLE IF NOT EXISTS chats (
            id TEXT PRIMARY KEY, title TEXT NOT NULL, project TEXT REFERENCES projects(id) ON DELETE SET NULL,
            model TEXT NOT NULL, modelName TEXT NOT NULL, adapter TEXT NOT NULL, updated REAL NOT NULL,
            transcript BLOB NOT NULL);
        CREATE INDEX IF NOT EXISTS byDate ON chats(updated DESC);
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { throw failure }
    }

    deinit { sqlite3_close(db) }

    private var failure: ChatFailure {
        ChatFailure("Couldn’t update chat history. \(String(cString: sqlite3_errmsg(db)))")
    }

    private func execute(_ sql: String, _ parameters: [String?] = [], data: Data? = nil,
                         row: (OpaquePointer) throws -> Void = { _ in }) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let s = statement else { throw failure }
        defer { sqlite3_finalize(s) }
        for (offset, value) in parameters.enumerated() {
            let i = Int32(offset + 1)
            let result = value.map { sqlite3_bind_text(s, i, $0, -1, transient) } ?? sqlite3_bind_null(s, i)
            guard result == SQLITE_OK else { throw failure }
        }
        if let data {
            let result = data.withUnsafeBytes {
                sqlite3_bind_blob(s, Int32(parameters.count + 1), $0.baseAddress, Int32($0.count), transient)
            }
            guard result == SQLITE_OK else { throw failure }
        }
        while true {
            switch sqlite3_step(s) {
            case SQLITE_ROW: try row(s)
            case SQLITE_DONE: return
            default: throw failure
            }
        }
    }

    private func column(_ s: OpaquePointer, _ i: Int32) -> String {
        sqlite3_column_text(s, i).map { String(cString: $0) } ?? ""
    }

    func list() throws -> ([ChatProject], [ChatSummary]) {
        var projects = [ChatProject](), chats = [ChatSummary]()
        try execute("SELECT id, name FROM projects ORDER BY name COLLATE NOCASE") { s in
            guard let id = UUID(uuidString: column(s, 0)) else { throw ChatFailure("Unreadable project ID.") }
            projects.append(.init(id: id, name: column(s, 1)))
        }
        try execute("SELECT id,title,project,model,modelName,adapter,updated FROM chats ORDER BY updated DESC") { s in
            guard let id = UUID(uuidString: column(s, 0)) else { throw ChatFailure("Unreadable chat ID.") }
            chats.append(.init(id: id, title: column(s, 1), project: UUID(uuidString: column(s, 2)),
                               model: column(s, 3), modelName: column(s, 4), adapter: column(s, 5),
                               updated: Date(timeIntervalSince1970: sqlite3_column_double(s, 6))))
        }
        return (projects, chats)
    }

    func save(_ chat: ChatSummary, turns: [Turn]) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try execute("""
            INSERT INTO chats VALUES(?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET updated=excluded.updated,transcript=excluded.transcript,
                model=excluded.model,modelName=excluded.modelName,adapter=excluded.adapter
            """, [chat.id.uuidString, chat.title, chat.project?.uuidString, chat.model, chat.modelName,
                  chat.adapter, String(chat.updated.timeIntervalSince1970)], data: try encoder.encode(turns))
    }

    func read(_ id: UUID) throws -> [Turn] {
        var turns: [Turn]?
        try execute("SELECT transcript FROM chats WHERE id=?", [id.uuidString]) { s in
            guard let ptr = sqlite3_column_blob(s, 0) else { return }
            let bytes = Data(bytes: ptr, count: Int(sqlite3_column_bytes(s, 0)))
            turns = try PropertyListDecoder().decode([Turn].self, from: bytes)
        }
        guard let turns else { throw ChatFailure("This chat is unavailable.") }
        return turns
    }

    func project(_ id: UUID, name: String) throws {
        try execute("INSERT INTO projects VALUES(?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name",
                    [id.uuidString, name])
    }
    func removeProject(_ id: UUID) throws { try execute("DELETE FROM projects WHERE id=?", [id.uuidString]) }
    func delete(_ id: UUID) throws { try execute("DELETE FROM chats WHERE id=?", [id.uuidString]) }
    func rename(_ id: UUID, title: String) throws {
        try execute("UPDATE chats SET title=? WHERE id=?", [title, id.uuidString])
    }
    func move(_ id: UUID, to project: UUID?) throws {
        try execute("UPDATE chats SET project=? WHERE id=?", [project?.uuidString, id.uuidString])
    }
}
