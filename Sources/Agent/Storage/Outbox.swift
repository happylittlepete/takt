import Foundation

/// Finished window batches waiting for the main app, in the agent's own sandbox
/// container. One sealed file per batch: appending never rewrites older batches,
/// and acknowledging just deletes files.
final class Outbox: @unchecked Sendable {
    /// ~30 days at one batch per 15 min.
    static let maxBatches = 3000
    /// Batches handed over per call (about a day), so a long absence of the app does
    /// not end in one huge message.
    static let pageSize = 96
    /// Batches kept in memory when the disk refuses them (full, not yet unlocked).
    static let maxUnwritten = 50

    private let lock = NSLock()
    private let directory: URL
    private let sealer: Sealer
    private let limit: Int
    private var unwritten: [WindowBatch] = []

    init(sealer: Sealer, root: URL? = nil, limit: Int = Outbox.maxBatches) throws {
        self.limit = limit
        let base: URL
        if let root {
            base = root
        } else {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            base = support.appending(path: "Takt", directoryHint: .isDirectory)
        }
        directory = base.appending(path: "Outbox", directoryHint: .isDirectory)
        self.sealer = sealer
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    var count: Int { lock.withLock { files().count + unwritten.count } }

    func append(_ batch: WindowBatch) {
        lock.withLock {
            unwritten.append(batch)
            writeOut()
            let all = files()
            if all.count > limit {
                for old in all.prefix(all.count - limit) { try? FileManager.default.removeItem(at: old) }
            }
        }
    }

    /// The oldest `max` batches.
    func pending(max: Int = Outbox.pageSize) -> [WindowBatch] {
        lock.withLock {
            writeOut()
            var batches: [WindowBatch] = []
            for file in files() {
                guard batches.count < max else { break }
                guard let data = try? Data(contentsOf: file) else { continue }
                do {
                    batches.append(try sealer.open(WindowBatch.self, from: data))
                } catch {
                    // Never readable again. Set aside, or it would block the queue and count
                    // as "not saved" forever.
                    AgentLog.storage.error("Unreadable batch set aside: \(error.localizedDescription, privacy: .public)")
                    let aside = file.deletingPathExtension().appendingPathExtension("unreadable")
                    try? FileManager.default.moveItem(at: file, to: aside)
                }
            }
            return batches
        }
    }

    func acknowledge(_ ids: Set<UUID>) {
        lock.withLock {
            for file in files() {
                guard let id = Self.batchID(of: file), ids.contains(id) else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Everything, including batches set aside.
    func removeAll() {
        lock.withLock {
            unwritten.removeAll()
            let all = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in all { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Writes what is waiting in memory, oldest first; stops at the first failure and
    /// tries again with the next batch.
    private func writeOut() {
        while let batch = unwritten.first {
            do {
                try sealer.seal(json: batch).write(to: url(for: batch), options: .atomic)
                unwritten.removeFirst()
            } catch {
                AgentLog.storage.error("Outbox write failed: \(error.localizedDescription, privacy: .public)")
                if unwritten.count > Self.maxUnwritten { unwritten.removeFirst() }
                return
            }
        }
    }

    // MARK: Files

    /// Sorted oldest first: the name starts with the zero-padded creation time.
    private func files() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "sealed" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// File name: 12-digit time, "-", batch ID.
    private static func batchID(of file: URL) -> UUID? {
        UUID(uuidString: String(file.deletingPathExtension().lastPathComponent.dropFirst(13)))
    }

    private func url(for batch: WindowBatch) -> URL {
        let stamp = String(format: "%012d", Int(batch.created.timeIntervalSince1970))
        return directory.appending(path: "\(stamp)-\(batch.id.uuidString).sealed")
    }
}
