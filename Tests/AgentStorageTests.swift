import CryptoKit
import Foundation
import Testing

struct SealerTests {
    @Test func roundTrip() throws {
        let sealer = Sealer(key: SymmetricKey(size: .bits256))
        let gap = Gap(id: UUID(), start: Date(timeIntervalSince1970: 1_000), end: Date(timeIntervalSince1970: 2_000),
                      reason: .sleep)
        let sealed = try sealer.seal(json: gap)
        #expect(try sealer.open(Gap.self, from: sealed) == gap)
    }

    @Test func wrongKeyCannotOpen() throws {
        let sealed = try Sealer(key: SymmetricKey(size: .bits256)).seal(Data("hello".utf8))
        #expect(throws: (any Error).self) { try Sealer(key: SymmetricKey(size: .bits256)).open(sealed) }
    }

    @Test func ciphertextDoesNotContainPlaintext() throws {
        let plaintext = Data("takt-plaintext-marker".utf8)
        let sealed = try Sealer(key: SymmetricKey(size: .bits256)).seal(plaintext)
        #expect(sealed.range(of: plaintext) == nil)
    }
}

struct OutboxTests {
    private func makeOutbox(limit: Int = Outbox.maxBatches) throws -> (Outbox, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "takt-outbox-\(UUID().uuidString)")
        return (try Outbox(sealer: Sealer(key: SymmetricKey(size: .bits256)), root: root, limit: limit), root)
    }

    private func batch(_ created: TimeInterval) -> WindowBatch {
        WindowBatch(id: UUID(), created: Date(timeIntervalSince1970: created),
                    keyboard: [], pointer: [], camera: [],
                    gaps: [Gap(id: UUID(), start: Date(timeIntervalSince1970: created - 60),
                               end: Date(timeIntervalSince1970: created), reason: .screenLocked)],
                    activity: [])
    }

    @Test func appendPendingAcknowledge() throws {
        let (outbox, root) = try makeOutbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = batch(1_000), b = batch(2_000)
        outbox.append(a)
        outbox.append(b)
        #expect(outbox.pending().map(\.id) == [a.id, b.id])
        outbox.acknowledge([a.id])
        #expect(outbox.pending().map(\.id) == [b.id])
        outbox.removeAll()
        #expect(outbox.count == 0)
    }

    @Test func capDropsOldestBatches() throws {
        let (outbox, root) = try makeOutbox(limit: 3)
        defer { try? FileManager.default.removeItem(at: root) }
        let batches = (1...5).map { batch(Double($0) * 1_000) }
        batches.forEach(outbox.append)
        #expect(outbox.pending().map(\.id) == batches.suffix(3).map(\.id))
    }

    @Test func handsOverPageByPage() throws {
        let (outbox, root) = try makeOutbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let batches = (1...5).map { batch(Double($0) * 1_000) }
        batches.forEach(outbox.append)
        #expect(outbox.pending(max: 2).map(\.id) == batches.prefix(2).map(\.id))
        outbox.acknowledge(Set(batches.prefix(2).map(\.id)))
        #expect(outbox.pending(max: 2).map(\.id) == batches[2..<4].map(\.id))
    }

    @Test func unreadableFileIsSetAsideAndDoesNotCount() throws {
        let (outbox, root) = try makeOutbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let good = batch(2_000)
        outbox.append(batch(1_000))
        let dir = root.appending(path: "Outbox")
        let first = try #require(try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        try Data("damaged".utf8).write(to: first)
        outbox.append(good)
        #expect(outbox.pending().map(\.id) == [good.id])
        #expect(outbox.count == 1)
        outbox.removeAll()
        #expect(try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).isEmpty)
    }

    @Test func failedWriteIsRepeatedNotLost() throws {
        let (outbox, root) = try makeOutbox()
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appending(path: "Outbox")
        try FileManager.default.removeItem(at: dir)          // the disk refuses
        let a = batch(1_000), b = batch(2_000)
        outbox.append(a)
        #expect(outbox.count == 1)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        outbox.append(b)
        #expect(outbox.pending().map(\.id) == [a.id, b.id])
    }

    @Test func filesOnDiskAreSealed() throws {
        let (outbox, root) = try makeOutbox()
        defer { try? FileManager.default.removeItem(at: root) }
        outbox.append(batch(1_000))
        let dir = root.appending(path: "Outbox")
        let file = try #require(try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        let bytes = try Data(contentsOf: file)
        #expect(bytes.range(of: Data("screenLocked".utf8)) == nil)
    }
}

struct CameraScheduleTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }

    private func at(_ day: Int, _ hour: Int) -> Date {
        // December 2026: the 21st is a Monday, the 26th a Saturday.
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: 30))!
    }

    @Test func disabledScheduleAllowsAlways() {
        var schedule = CameraSchedule.workdays
        schedule.enabled = false
        #expect(schedule.allows(at(26, 3), calendar: calendar))
    }

    @Test func workdaysWithinHours() {
        var schedule = CameraSchedule.workdays
        schedule.enabled = true
        #expect(schedule.allows(at(21, 9), calendar: calendar))
        #expect(schedule.allows(at(21, 17), calendar: calendar))
        #expect(!schedule.allows(at(21, 18), calendar: calendar))   // end hour is exclusive
        #expect(!schedule.allows(at(21, 8), calendar: calendar))
        #expect(!schedule.allows(at(26, 10), calendar: calendar))   // Saturday
    }
}

struct AppCategoryClassifierTests {
    @Test func exactMatches() {
        #expect(AppCategoryClassifier.category(for: "com.apple.dt.Xcode") == .coding)
        #expect(AppCategoryClassifier.category(for: "com.apple.mail") == .communication)
        #expect(AppCategoryClassifier.category(for: "com.apple.Safari") == .browser)
        #expect(AppCategoryClassifier.category(for: "com.apple.iWork.Pages") == .writing)
    }

    @Test func prefixMatches() {
        #expect(AppCategoryClassifier.category(for: "com.jetbrains.intellij") == .coding)
        #expect(AppCategoryClassifier.category(for: "com.google.Chrome.canary") == .browser)
    }

    @Test func unknownAndMissingAreOther() {
        #expect(AppCategoryClassifier.category(for: "com.example.Unknown") == .other)
        #expect(AppCategoryClassifier.category(for: nil) == .other)
    }
}
