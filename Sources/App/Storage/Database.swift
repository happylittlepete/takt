import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum DatabaseError: LocalizedError {
    case open(String)
    case statement(String)
    case backup(String)
    case containerUnavailable

    var errorDescription: String? {
        switch self {
        case .open(let reason): "It does not open (\(reason))."
        case .statement(let reason): "The database refused (\(reason))."
        case .backup(let reason): "The backup did not work (\(reason))."
        case .containerUnavailable: "Takt's data folder is not available. Is the app signed with your team?"
        }
    }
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
        /// What you typed outside the log (`PrivateSettings`).
        case setting
    }

    /// What had to happen before the database could be opened. The old file is always kept
    /// next to the new one until you delete all data.
    enum Recovery: Sendable, Equatable {
        /// Damaged, replaced by the backup of that day.
        case restoredBackup(day: String)
        /// Damaged, and no backup could be used.
        case startedEmpty
        /// Written with a key that is not in this Mac's keychain (moved from another Mac).
        case keyMissing
    }

    static let backupsToKeep = 7
    static let schemaVersion: Int32 = 1
    /// Wait this long for another connection instead of failing at once, milliseconds.
    static let busyTimeout: Int32 = 5_000

    /// Tables cleared by the retention setting (baseline and settings are not raw data).
    static let retentionTables: [Table] = [
        .windowKeyboard, .windowPointer, .windowCamera, .windowContext,
        .event, .selfReport, .reactionTest, .gap,
    ]

    let directory: URL
    private(set) var recovery: Recovery?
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
        if try isDamaged() {
            try setAside(as: "corrupt")
            recovery = try restoreNewestGoodBackup().map { .restoredBackup(day: $0) } ?? .startedEmpty
        } else if try !isReadable() {
            // New rows under a new key next to old ones nobody can read would look like
            // an empty log. Start over, keep the old file, and say so.
            try setAside(as: "locked")
            recovery = .keyMissing
        }
        if db == nil { try open() }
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

    /// Returns false if a row with this ID was already there and `replace` is off.
    @discardableResult
    func insert<T: Encodable>(_ value: T, id: UUID, time: Date, into table: Table, replace: Bool = false) throws -> Bool {
        let payload = try sealer.seal(json: value)
        let verb = replace ? "INSERT OR REPLACE" : "INSERT OR IGNORE"
        var added = false
        try withStatement("\(verb) INTO \(table.rawValue) (id, time, payload) VALUES (?, ?, ?);") { stmt in
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(stmt, 2, time.timeIntervalSince1970)
            _ = payload.withUnsafeBytes { bytes in
                sqlite3_bind_blob(stmt, 3, bytes.baseAddress, Int32(payload.count), SQLITE_TRANSIENT)
            }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw DatabaseError.statement(lastError) }
            added = sqlite3_changes(db) > 0
        }
        return added
    }

    func fetch<T: Decodable>(_ type: T.Type, from table: Table, since start: Date,
                             until end: Date = .distantFuture) throws -> [T] {
        var results: [T] = []
        try withStatement("SELECT payload FROM \(table.rawValue) WHERE time >= ? AND time < ? ORDER BY time;") { stmt in
            sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
            var step = sqlite3_step(stmt)
            while step == SQLITE_ROW {
                if let blob = sqlite3_column_blob(stmt, 0) {
                    let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 0)))
                    if let value = try? sealer.open(T.self, from: data) { results.append(value) }
                }
                step = sqlite3_step(stmt)
            }
            guard step == SQLITE_DONE else { throw DatabaseError.statement(lastError) }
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
        try transaction { for table in Table.allCases { try exec("DELETE FROM \(table.rawValue);") } }
        try exec("VACUUM;")
        // Old rows can live on in the write-ahead log and in copies set aside.
        try exec("PRAGMA wal_checkpoint(TRUNCATE);")
        let fm = FileManager.default
        if fm.fileExists(atPath: backupFolder.path) { try fm.removeItem(at: backupFolder) }
        for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where file.lastPathComponent.hasPrefix(Self.asidePrefix) {
            try fm.removeItem(at: file)
        }
    }

    // MARK: Batches from the agent, import

    func store(_ batch: WindowBatch) throws {
        _ = try transaction { try insertAll(batch) }
    }

    /// Adds what is not there yet and returns the number of new rows. All or nothing.
    func add(_ bundle: ExportBundle) throws -> Int {
        try transaction {
            var added = try insertAll(bundle.windows)
            for e in bundle.events where try insert(e, id: e.id, time: e.time, into: .event) { added += 1 }
            for r in bundle.selfReports where try insert(r, id: r.id, time: r.time, into: .selfReport) { added += 1 }
            for t in bundle.reactionTests where try insert(t, id: t.id, time: t.time, into: .reactionTest) { added += 1 }
            return added
        }
    }

    @discardableResult
    private func insertAll(_ batch: WindowBatch) throws -> Int {
        var added = 0
        for w in batch.keyboard where try insert(w, id: w.id, time: w.start, into: .windowKeyboard) { added += 1 }
        for w in batch.pointer where try insert(w, id: w.id, time: w.start, into: .windowPointer) { added += 1 }
        for w in batch.camera where try insert(w, id: w.id, time: w.start, into: .windowCamera) { added += 1 }
        for g in batch.gaps where try insert(g, id: g.id, time: g.start, into: .gap) { added += 1 }
        for w in batch.activity ?? [] where try insert(w, id: w.id, time: w.start, into: .windowContext) { added += 1 }
        return added
    }

    private func transaction<T>(_ work: () throws -> T) throws -> T {
        try lock.withLock {
            try exec("BEGIN;")
            do {
                let result = try work()
                try exec("COMMIT;")
                return result
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    // MARK: Integrity and backup

    private static let asidePrefix = "takt-"
    private var backupFolder: URL { directory.appending(path: "Backups", directoryHint: .isDirectory) }

    /// Throws if SQLite cannot tell (locked by another program, disk error): a database
    /// that is only busy must never be replaced by an older backup.
    private func isDamaged() throws -> Bool {
        func damaged(_ code: Int32) throws -> Bool {
            if code == SQLITE_CORRUPT || code == SQLITE_NOTADB { return true }
            throw DatabaseError.open(lastError)
        }
        return try lock.withLock {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            let prepared = sqlite3_prepare_v2(db, "PRAGMA integrity_check;", -1, &stmt, nil)
            guard prepared == SQLITE_OK else { return try damaged(prepared) }
            let step = sqlite3_step(stmt)
            guard step == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return try damaged(step) }
            return String(cString: text) != "ok"
        }
    }

    /// Whether the key fits: the newest row of at least one table opens, or there are no rows.
    private func isReadable() throws -> Bool {
        var hasRows = false
        for table in try existingTables() {
            var payload: Data?
            try withStatement("SELECT payload FROM \(table.rawValue) ORDER BY time DESC LIMIT 1;") { stmt in
                guard sqlite3_step(stmt) == SQLITE_ROW, let blob = sqlite3_column_blob(stmt, 0) else { return }
                payload = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 0)))
            }
            guard let payload else { continue }
            if (try? sealer.open(payload)) != nil { return true }
            hasRows = true
        }
        return !hasRows
    }

    private func existingTables() throws -> [Table] {
        var names: Set<String> = []
        try withStatement("SELECT name FROM sqlite_master WHERE type = 'table';") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let name = sqlite3_column_text(stmt, 0) { names.insert(String(cString: name)) }
            }
        }
        return Table.allCases.filter { names.contains($0.rawValue) }
    }

    /// Daily copy inside the container. Payloads are already sealed. An older backup is
    /// only replaced or dropped once the new one is complete.
    func backup(now: Date = Date()) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: backupFolder, withIntermediateDirectories: true)
        let day = now.formatted(.iso8601.year().month().day())
        let target = backupFolder.appending(path: "takt-\(day).sqlite")
        let partial = backupFolder.appending(path: "takt-\(day).partial")
        try? fm.removeItem(at: partial)
        do {
            try copyDatabase(to: partial)
        } catch {
            try? fm.removeItem(at: partial)
            throw error
        }
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: partial)
        } else {
            try fm.moveItem(at: partial, to: target)
        }
        for old in backups().dropFirst(Self.backupsToKeep) { try? fm.removeItem(at: old) }
    }

    private func copyDatabase(to url: URL) throws {
        var destination: OpaquePointer?
        defer { sqlite3_close(destination) }
        guard sqlite3_open(url.path, &destination) == SQLITE_OK else { throw DatabaseError.backup("no access") }
        try lock.withLock {
            guard let handle = sqlite3_backup_init(destination, "main", db, "main") else {
                throw DatabaseError.backup("no start")
            }
            let step = sqlite3_backup_step(handle, -1)
            let finish = sqlite3_backup_finish(handle)
            guard step == SQLITE_DONE, finish == SQLITE_OK else {
                throw DatabaseError.backup(String(cString: sqlite3_errstr(step == SQLITE_DONE ? finish : step)))
            }
        }
    }

    /// Newest first.
    private func backups() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: backupFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "sqlite" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Closes the database and renames it, with its write-ahead log.
    private func setAside(as reason: String) throws {
        close()
        let name = "\(Self.asidePrefix)\(reason)-\(Int(Date().timeIntervalSince1970)).sqlite"
        let fm = FileManager.default
        try fm.moveItem(at: fileURL, to: directory.appending(path: name))
        if fm.fileExists(atPath: fileURL.path + "-wal") {
            try fm.moveItem(at: URL(filePath: fileURL.path + "-wal"), to: directory.appending(path: name + "-wal"))
        }
        try? fm.removeItem(at: URL(filePath: fileURL.path + "-shm"))
    }

    /// Leaves the restored database open and returns its day; nil = no usable backup.
    private func restoreNewestGoodBackup() throws -> String? {
        let fm = FileManager.default
        for backup in backups() {
            try fm.copyItem(at: backup, to: fileURL)
            do {
                try open()
                if try !isDamaged(), try isReadable() {
                    return String(backup.deletingPathExtension().lastPathComponent.dropFirst(Self.asidePrefix.count))
                }
            } catch {}
            close()
            for suffix in ["", "-wal", "-shm"] { try? fm.removeItem(at: URL(filePath: fileURL.path + suffix)) }
        }
        return nil
    }

    // MARK: SQLite plumbing

    private func open() throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(fileURL.path, &db, flags, nil) == SQLITE_OK else {
            throw DatabaseError.open(lastError)
        }
        sqlite3_busy_timeout(db, Self.busyTimeout)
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
