import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum DatabaseError: Error {
    case open(String)
    case statement(String)
    case containerUnavailable
}

/// SQLite in WAL mode inside the app-group container. Each row stores an indexable
/// time plus an AES-GCM sealed JSON payload; values are never stored in plaintext.
final class Database: @unchecked Sendable {
    enum Table: String, CaseIterable {
        case windowKeyboard = "window_keyboard"
        case windowPointer = "window_pointer"
        case windowCamera = "window_camera"
        case windowContext = "window_context"
        case event
        case selfReport = "self_report"
        case reactionTest = "reaction_test"
        case gap
        case baseline
    }

    static let backupsToKeep = 7
    static let schemaVersion: Int32 = 1

    /// Tables cleared by the retention setting (the baseline is derived, not raw data).
    static let retentionTables: [Table] = [
        .windowKeyboard, .windowPointer, .windowCamera, .windowContext,
        .event, .selfReport, .reactionTest, .gap,
    ]

    let directory: URL
    private let fileURL: URL
    private let sealer: Sealer
    private var db: OpaquePointer?
    /// Recursive: a transaction holds it, so an entry saved meanwhile on another thread
    /// is not rolled back along with a failed batch.
    private let lock = NSRecursiveLock()

    static func defaultDirectory() throws -> URL {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Config.appGroupID)
        else { throw DatabaseError.containerUnavailable }
        return container.appending(path: "Database", directoryHint: .isDirectory)
    }

    init(directory: URL, sealer: Sealer) throws {
        self.directory = directory
        self.fileURL = directory.appending(path: "takt.sqlite")
        self.sealer = sealer
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try open()
        if !integrityCheck() {
            close()
            try recoverFromBackup()
            try open()
        }
        try exec("PRAGMA journal_mode=WAL;")
        try exec("PRAGMA synchronous=NORMAL;")
        try createSchema()
        try migrate()
    }

    // MARK: Migration

    /// Schema version 1 is the first Takt schema. Future steps go here, keyed on
    /// `PRAGMA user_version`.
    private func migrate() throws {
        var version: Int32 = 0
        try withStatement("PRAGMA user_version;") { stmt in
            if sqlite3_step(stmt) == SQLITE_ROW { version = sqlite3_column_int(stmt, 0) }
        }
        guard version < Self.schemaVersion else { return }
        try exec("PRAGMA user_version = \(Self.schemaVersion);")
    }

    deinit { close() }

    // MARK: Generic access

    func insert<T: Encodable>(_ value: T, id: UUID, time: Date, into table: Table, replace: Bool = false) throws {
        let payload = try sealer.seal(json: value)
        let verb = replace ? "INSERT OR REPLACE" : "INSERT OR IGNORE"
        try withStatement("\(verb) INTO \(table.rawValue) (id, time, payload) VALUES (?, ?, ?);") { stmt in
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(stmt, 2, time.timeIntervalSince1970)
            _ = payload.withUnsafeBytes { bytes in
                sqlite3_bind_blob(stmt, 3, bytes.baseAddress, Int32(payload.count), SQLITE_TRANSIENT)
            }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw DatabaseError.statement(lastError) }
        }
    }

    func fetch<T: Decodable>(_ type: T.Type, from table: Table, since start: Date,
                             until end: Date = .distantFuture) throws -> [T] {
        var results: [T] = []
        try withStatement("SELECT payload FROM \(table.rawValue) WHERE time >= ? AND time < ? ORDER BY time;") { stmt in
            sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let blob = sqlite3_column_blob(stmt, 0) else { continue }
                let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 0)))
                if let value = try? sealer.open(T.self, from: data) { results.append(value) }
            }
        }
        return results
    }

    /// Insert or replace (edit, move in time).
    func upsert<T: Encodable>(_ value: T, id: UUID, time: Date, into table: Table) throws {
        try insert(value, id: id, time: time, into: table, replace: true)
    }

    func count(_ table: Table) -> Int {
        var n = 0
        try? withStatement("SELECT COUNT(*) FROM \(table.rawValue);") { stmt in
            if sqlite3_step(stmt) == SQLITE_ROW { n = Int(sqlite3_column_int64(stmt, 0)) }
        }
        return n
    }

    func oldestTime(_ table: Table) -> Date? { edgeTime("MIN", table) }
    func newestTime(_ table: Table) -> Date? { edgeTime("MAX", table) }

    private func edgeTime(_ function: String, _ table: Table) -> Date? {
        var result: Date?
        try? withStatement("SELECT \(function)(time) FROM \(table.rawValue);") { stmt in
            if sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL {
                result = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
            }
        }
        return result
    }

    /// Size of the database file plus WAL, bytes.
    var fileSize: Int64 {
        [fileURL.path, fileURL.path + "-wal"].reduce(Int64(0)) { sum, path in
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
            return sum + size
        }
    }

    /// Retention: delete raw rows older than `date`.
    func deleteOlder(than date: Date) throws {
        for table in Self.retentionTables {
            try withStatement("DELETE FROM \(table.rawValue) WHERE time < ?;") { stmt in
                sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw DatabaseError.statement(lastError) }
            }
        }
    }

    func delete(id: UUID, from table: Table) throws {
        try withStatement("DELETE FROM \(table.rawValue) WHERE id = ?;") { stmt in
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw DatabaseError.statement(lastError) }
        }
    }

    func deleteAll() throws {
        for table in Table.allCases { try exec("DELETE FROM \(table.rawValue);") }
        try exec("VACUUM;")
        // Old rows can live on in the write-ahead log and in copies set aside as damaged.
        try exec("PRAGMA wal_checkpoint(TRUNCATE);")
        let fm = FileManager.default
        try? fm.removeItem(at: directory.appending(path: "Backups"))
        for file in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where file.lastPathComponent.hasPrefix("takt-corrupt-") {
            try? fm.removeItem(at: file)
        }
    }

    // MARK: Batches from the agent

    func store(_ batch: WindowBatch) throws {
        try lock.withLock { try storeInTransaction(batch) }
    }

    private func storeInTransaction(_ batch: WindowBatch) throws {
        try exec("BEGIN;")
        do {
            for w in batch.keyboard { try insert(w, id: w.id, time: w.start, into: .windowKeyboard) }
            for w in batch.pointer { try insert(w, id: w.id, time: w.start, into: .windowPointer) }
            for w in batch.camera { try insert(w, id: w.id, time: w.start, into: .windowCamera) }
            for g in batch.gaps { try insert(g, id: g.id, time: g.start, into: .gap) }
            for w in batch.activity ?? [] { try insert(w, id: w.id, time: w.start, into: .windowContext) }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    // MARK: Integrity and backup

    func integrityCheck() -> Bool {
        var ok = false
        try? withStatement("PRAGMA integrity_check;") { stmt in
            if sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) {
                ok = String(cString: text) == "ok"
            }
        }
        return ok
    }

    /// Daily copy inside the container. Payloads are already sealed.
    func backup(now: Date = Date()) throws {
        let folder = directory.appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let day = now.formatted(.iso8601.year().month().day())
        let target = folder.appending(path: "takt-\(day).sqlite")

        var destination: OpaquePointer?
        guard sqlite3_open(target.path, &destination) == SQLITE_OK else {
            sqlite3_close(destination)
            throw DatabaseError.open("backup target")
        }
        defer { sqlite3_close(destination) }
        try lock.withLock {
            guard let handle = sqlite3_backup_init(destination, "main", db, "main") else {
                throw DatabaseError.statement("backup init")
            }
            sqlite3_backup_step(handle, -1)
            sqlite3_backup_finish(handle)
        }

        let existing = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let sorted = existing.filter { $0.pathExtension == "sqlite" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in sorted.dropFirst(Self.backupsToKeep) { try? FileManager.default.removeItem(at: old) }
    }

    private func recoverFromBackup() throws {
        let fm = FileManager.default
        let broken = directory.appending(path: "takt-corrupt-\(Int(Date().timeIntervalSince1970)).sqlite")
        try? fm.moveItem(at: fileURL, to: broken)
        for suffix in ["-wal", "-shm"] {
            try? fm.removeItem(at: URL(filePath: fileURL.path + suffix))
        }
        let folder = directory.appending(path: "Backups")
        let latest = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "sqlite" }
            .max { $0.lastPathComponent < $1.lastPathComponent }
        if let latest { try fm.copyItem(at: latest, to: fileURL) }
    }

    // MARK: SQLite plumbing

    private func open() throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(fileURL.path, &db, flags, nil) == SQLITE_OK else {
            throw DatabaseError.open(lastError)
        }
    }

    private func close() {
        if let db { sqlite3_close(db) }
        db = nil
    }

    private func createSchema() throws {
        for table in Table.allCases {
            try exec("""
                CREATE TABLE IF NOT EXISTS \(table.rawValue) (
                    id TEXT PRIMARY KEY,
                    time REAL NOT NULL,
                    payload BLOB NOT NULL
                );
                CREATE INDEX IF NOT EXISTS \(table.rawValue)_time ON \(table.rawValue)(time);
                """)
        }
    }

    private func exec(_ sql: String) throws {
        try lock.withLock {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw DatabaseError.statement(lastError)
            }
        }
    }

    private func withStatement(_ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
        try lock.withLock {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw DatabaseError.statement(lastError)
            }
            defer { sqlite3_finalize(stmt) }
            try body(stmt)
        }
    }

    private var lastError: String {
        db.map { String(cString: sqlite3_errmsg($0)) } ?? "no database"
    }
}
