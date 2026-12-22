import Foundation

/// Finished window batches waiting for the main app, in the agent's own sandbox
/// container. One sealed file per batch: appending never rewrites older batches,
/// and acknowledging just deletes files.
final class Outbox: @unchecked Sendable {
    /// ~30 days at one batch per 15 min.
    static let maxBatches = 3000

    private let lock = NSLock()
    private let directory: URL
    private let sealer: Sealer
    private let limit: Int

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

    var count: Int { lock.withLock { files().count } }

    func append(_ batch: WindowBatch) {
        lock.withLock {
            do {
                let data = try sealer.seal(json: batch)
                try data.write(to: url(for: batch), options: .atomic)
            } catch {
                AgentLog.storage.error("Outbox write failed: \(error.localizedDescription, privacy: .public)")
            }
            let all = files()
            if all.count > limit {
                for old in all.prefix(all.count - limit) { try? FileManager.default.removeItem(at: old) }
            }
        }
    }

    func pending() -> [WindowBatch] {
        lock.withLock {
            files().compactMap { file in
                guard let data = try? Data(contentsOf: file) else { return nil }
                return try? sealer.open(WindowBatch.self, from: data)
            }
        }
    }

    func acknowledge(_ ids: Set<UUID>) {
        lock.withLock {
            for file in files() where ids.contains(where: { file.lastPathComponent.contains($0.uuidString) }) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func removeAll() {
        lock.withLock {
            for file in files() { try? FileManager.default.removeItem(at: file) }
        }
    }

    // MARK: Files

    /// Sorted oldest first: the name starts with the zero-padded creation time.
    private func files() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "sealed" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func url(for batch: WindowBatch) -> URL {
        let stamp = String(format: "%012d", Int(batch.created.timeIntervalSince1970))
        return directory.appending(path: "\(stamp)-\(batch.id.uuidString).sealed")
    }
}
