import CryptoKit
import Foundation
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
}
