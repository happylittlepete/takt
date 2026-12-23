import CryptoKit
import Foundation
import SQLite3
import Testing

struct DatabaseTests {
    private func tempDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "takt-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test func freshDatabaseStoresAndReopensEvents() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sealer = Sealer(key: SymmetricKey(size: .bits256))
        let starter = LogEvent(time: Date(timeIntervalSince1970: 1_000_000), kind: .starter, quantity: 20, name: "Caffeine")
        do {
            let db = try Database(directory: dir, sealer: sealer)
            try db.insert(starter, id: starter.id, time: starter.time, into: .event)
        }
        let db = try Database(directory: dir, sealer: sealer)
        let events = try db.fetch(LogEvent.self, from: .event, since: .distantPast)
        #expect(events.count == 1)
        #expect(events.first?.asStarter?.amount == 20)
    }

    @Test func retentionDeletesOldRows() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try Database(directory: dir, sealer: Sealer(key: SymmetricKey(size: .bits256)))
        let old = LogEvent(time: Date(timeIntervalSince1970: 0), kind: .caffeine, quantity: 80)
        let new = LogEvent(time: Date(), kind: .caffeine, quantity: 80)
        try db.insert(old, id: old.id, time: old.time, into: .event)
        try db.insert(new, id: new.id, time: new.time, into: .event)
        try db.deleteOlder(than: Date().addingTimeInterval(-86_400))
        #expect(db.count(.event) == 1)
        #expect(db.oldestTime(.event) != nil)
    }

    // MARK: Damage, keys, backups

    private let sealer = Sealer(key: SymmetricKey(size: .bits256))

    private func event(_ time: TimeInterval) -> LogEvent {
        LogEvent(time: Date(timeIntervalSince1970: time), kind: .caffeine, quantity: 80)
    }

    private func insert(_ event: LogEvent, into db: Database) throws {
        try db.insert(event, id: event.id, time: event.time, into: .event)
    }

    private func files(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path)
    }

    private func damage(_ file: URL) throws {
        try Data(repeating: 0x5A, count: 20_000).write(to: file)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
    }

    @Test func damagedDatabaseComesBackFromTheNewestGoodBackup() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            let db = try Database(directory: dir, sealer: sealer)
            try insert(event(1_000), into: db)
            try db.backup(now: Date(timeIntervalSince1970: 1_790_000_000))
            try insert(event(2_000), into: db)
            try db.backup(now: Date(timeIntervalSince1970: 1_790_100_000))
            #expect(db.recovery == nil)
        }
        let backups = dir.appending(path: "Backups")
        let newest = try #require(try files(backups).filter { $0.hasSuffix(".sqlite") }.max())
        try damage(backups.appending(path: newest))
        try damage(dir.appending(path: "takt.sqlite"))

        let db = try Database(directory: dir, sealer: sealer)
        #expect(db.count(.event) == 1)
        guard case .restoredBackup(let day) = db.recovery else { Issue.record("expected a restored backup"); return }
        #expect(!newest.contains(day))
        #expect(try files(dir).contains { $0.hasPrefix("takt-corrupt-") })
    }

    @Test func damagedDatabaseWithoutBackupStartsEmpty() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        do { try insert(event(1_000), into: Database(directory: dir, sealer: sealer)) }
        try damage(dir.appending(path: "takt.sqlite"))
        let db = try Database(directory: dir, sealer: sealer)
        #expect(db.recovery == .startedEmpty)
        #expect(db.count(.event) == 0)
        try insert(event(2_000), into: db)
        #expect(db.count(.event) == 1)
    }

    /// Being locked is not being damaged: the database must stay where it is.
    @Test func busyDatabaseIsNotReplaced() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        do { try insert(event(1_000), into: Database(directory: dir, sealer: sealer)) }
        var other: OpaquePointer?
        #expect(sqlite3_open(dir.appending(path: "takt.sqlite").path, &other) == SQLITE_OK)
        for sql in ["PRAGMA locking_mode=EXCLUSIVE;", "BEGIN EXCLUSIVE;"] { sqlite3_exec(other, sql, nil, nil, nil) }
        #expect(throws: (any Error).self) { _ = try Database(directory: dir, sealer: sealer) }
        sqlite3_close(other)
        #expect(try !files(dir).contains { $0.hasPrefix("takt-") })
        let db = try Database(directory: dir, sealer: sealer)
        #expect(db.recovery == nil)
        #expect(db.count(.event) == 1)
    }

    @Test func databaseFromAnotherMacIsKeptAndReported() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        do { try insert(event(1_000), into: Database(directory: dir, sealer: sealer)) }
        let db = try Database(directory: dir, sealer: Sealer(key: SymmetricKey(size: .bits256)))
        #expect(db.recovery == .keyMissing)
        #expect(db.count(.event) == 0)
        #expect(try files(dir).contains { $0.hasPrefix("takt-locked-") })
    }

    @Test func failedBackupKeepsTheOldOne() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let day = Date(timeIntervalSince1970: 1_790_000_000)
        let db = try Database(directory: dir, sealer: sealer)
        try insert(event(1_000), into: db)
        try db.backup(now: day)
        let folder = dir.appending(path: "Backups")
        let before = try files(folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        #expect(throws: (any Error).self) { try db.backup(now: day) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        #expect(try files(folder) == before)
        #expect(before.count == 1)
    }

    @Test func deletingEverythingLeavesNoCopies() throws {
        let dir = tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        do { try insert(event(1_000), into: Database(directory: dir, sealer: sealer)) }
        let db = try Database(directory: dir, sealer: Sealer(key: SymmetricKey(size: .bits256)))   // sets a copy aside
        try insert(event(2_000), into: db)
        try PrivateSettings(usualStarters: [.init(name: "Green tea", amount: 1)]).save(to: db)
        try db.backup()
        try db.deleteAll()
        #expect(Database.Table.allCases.allSatisfy { db.count($0) == 0 })
        #expect(try files(dir).allSatisfy { $0.hasPrefix("takt.sqlite") })
    }
}

struct PrivateSettingsTests {
    @Test func movesFromTheSettingsFileOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "takt-test-\(UUID().uuidString)")
        let suite = "takt-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: dir); defaults.removePersistentDomain(forName: suite) }
        let usual = [StarterPreset(name: "Green tea", amount: 1, unit: "cup")]
        defaults.set(try JSONEncoder().encode(usual), forKey: "usualStarters")
        defaults.set("Why Tuesdays?", forKey: "reportQuestions")

        let db = try Database(directory: dir, sealer: Sealer(key: SymmetricKey(size: .bits256)))
        let moved = try PrivateSettings.load(from: db, movingFrom: defaults)
        #expect(moved == PrivateSettings(usualStarters: usual, reportQuestions: "Why Tuesdays?"))
        #expect(defaults.object(forKey: "usualStarters") == nil)
        #expect(defaults.object(forKey: "reportQuestions") == nil)
        #expect(try PrivateSettings.load(from: db, movingFrom: defaults) == moved)
    }
}

struct ExportBundleTests {
    private func database() throws -> (Database, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "takt-test-\(UUID().uuidString)")
        return (try Database(directory: dir, sealer: Sealer(key: SymmetricKey(size: .bits256))), dir)
    }

    /// A whole simulated month to another Mac, twice.
    @Test func exportMovesEverythingAndNeverDuplicates() throws {
        let (old, oldDir) = try database()
        let (new, newDir) = try database()
        defer { for dir in [oldDir, newDir] { try? FileManager.default.removeItem(at: dir) } }
        let data = Simulator.dataset(SimulatedPerson())
        try old.store(WindowBatch(id: UUID(), created: Date(), keyboard: data.keyboard, pointer: data.pointer,
                                  camera: data.camera, gaps: data.gaps, activity: data.context))
        for e in data.events { try old.insert(e, id: e.id, time: e.time, into: .event) }
        for r in data.selfReports { try old.insert(r, id: r.id, time: r.time, into: .selfReport) }
        for t in data.reactionTests { try old.insert(t, id: t.id, time: t.time, into: .reactionTest) }

        let settings = PrivateSettings(usualStarters: [.init(name: "Green tea", amount: 1, unit: "cup")],
                                       reportQuestions: "Why Tuesdays?")
        let json = try ExportBundle(database: old, baseline: .empty, settings: settings).json()
        let bundle = try ExportBundle(json: json)
        #expect(bundle.usualStarters == settings.usualStarters)
        #expect(bundle.reportQuestions == settings.reportQuestions)

        let added = try new.add(bundle)
        let tables = Database.retentionTables
        #expect(added == tables.reduce(0) { $0 + old.count($1) })
        #expect(tables.allSatisfy { new.count($0) == old.count($0) && new.count($0) > 0 })
        let first = try #require(try new.fetch(KeyboardWindow.self, from: .windowKeyboard, since: .distantPast).first)
        let original = try #require(try old.fetch(KeyboardWindow.self, from: .windowKeyboard, since: .distantPast)
            .first { $0.id == first.id })
        #expect(first.holdMedianMs == original.holdMedianMs)
        #expect(abs(first.start.timeIntervalSince(original.start)) < 1)
        #expect(try new.add(bundle) == 0)
    }

    @Test func otherFilesAreRefused() {
        #expect(throws: DecodingError.self) { try ExportBundle(json: Data("{\"hello\": 1}".utf8)) }
        #expect(throws: DecodingError.self) { try ExportBundle(json: Data("time,drift".utf8)) }
    }
}

@MainActor
struct InstanceLockTests {
    @Test func secondProcessIsTurnedAway() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "takt-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // A lock belongs to the opened file, so a second open stands in for a second process.
        let other = open(dir.appending(path: "running.lock").path, O_CREAT | O_RDWR, 0o600)
        #expect(flock(other, LOCK_EX | LOCK_NB) == 0)
        #expect(!InstanceLock.acquire(in: dir))
        close(other)
        #expect(InstanceLock.acquire(in: dir))
        #expect(InstanceLock.acquire(in: dir))
    }
}
