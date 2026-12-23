import Foundation

/// One Takt per database. Two copies (a build next to the installed app) would both fetch
/// windows, ask every question twice and overwrite each other's settings.
@MainActor
enum InstanceLock {
    /// Held until the process ends; the system releases it after a crash too.
    private static var descriptor: Int32 = -1

    /// False only if another process holds the lock. If the lock file cannot be used at
    /// all, Takt starts anyway: opening the database will name the real problem.
    static func acquire(in directory: URL) -> Bool {
        guard descriptor < 0 else { return true }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = open(directory.appending(path: "running.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else { return true }
        if flock(file, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK {
            close(file)
            return false
        }
        descriptor = file
        return true
    }
}
