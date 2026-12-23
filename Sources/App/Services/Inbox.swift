import CryptoKit
import Foundation

/// Phone to Mac without network: an iPhone Shortcut appends lines to a text file
/// in iCloud Drive, and Takt reads that one file, read-only, through a
/// security-scoped bookmark the user chose. iCloud syncs the file by the user's
/// choice; Takt itself still has no network entitlement.
///
/// Line format (comma-separated, `#` starts a comment):
///
///     2026-12-21T07:42:00+01:00,starter,200,L-theanine,mg
///     2026-12-21T07:00:00+01:00,sleep,6.5
///     2026-12-21T15:10:00+01:00,fade
///     2026-12-21T16:00:00+01:00,checkin,3
///
/// See docs/shortcuts.md.
enum InboxLine: Equatable, Sendable {
    case event(LogEvent)
    case checkIn(time: Date, focus: Int, id: UUID)

    var id: UUID {
        switch self {
        case .event(let e): e.id
        case .checkIn(_, _, let id): id
        }
    }
}

enum InboxParser {
    /// Accepted kind words (a few are older spellings). Anything else is skipped.
    static let kinds: [String: EventKind] = [
        "starter": .starter, "start": .starter, "dose": .starter, "intake": .starter,
        "nostarter": .noStarter, "no-starter": .noStarter, "nodose": .noStarter, "no-dose": .noStarter,
        "fade": .waningFelt, "fading": .waningFelt,
        "caffeine": .caffeine, "coffee": .caffeine,
        "sleep": .sleep,
        "exercise": .exercise, "alcohol": .alcohol, "meal": .meal,
        "stress": .stress, "illness": .illness,
    ]

    static func parse(_ text: String) -> [InboxLine] {
        text.split(whereSeparator: \.isNewline).compactMap { parse(line: String($0)) }
    }

    static func parse(line raw: String) -> InboxLine? {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard fields.count >= 2, let time = date(fields[0]) else { return nil }
        let word = fields[1].lowercased()
        // "nan" and "inf" are numbers to Swift, but not amounts.
        var quantity = fields.count > 2 ? Double(fields[2]).flatMap { $0.isFinite ? $0 : nil } : nil
        // An iPhone set to German or French writes 6.5 hours as "6,5".
        if word == "sleep", fields.count == 4, !fields[3].isEmpty, fields[3].allSatisfy(\.isWholeNumber) {
            quantity = Double("\(fields[2]).\(fields[3])")
        }
        let label = word != "sleep" && fields.count > 3 && !fields[3].isEmpty ? fields[3] : nil
        let unit = fields.count > 4 && StarterUnit.all.contains(fields[4]) ? fields[4] : nil
        let id = stableID(line)

        if word == "checkin" || word == "focus" {
            guard let q = quantity, (1.0..<6.0).contains(q) else { return nil }
            return .checkIn(time: time, focus: Int(q), id: id)
        }
        guard let kind = kinds[word] else { return nil }
        return .event(LogEvent(id: id, time: time, kind: kind, quantity: quantity,
                               name: kind == .starter ? (label ?? "") : nil,
                               amountUnit: kind == .starter ? unit : nil,
                               label: kind == .starter ? nil : label, note: "inbox"))
    }

    static func date(_ text: String) -> Date? {
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime]
        if let d = full.date(from: text) { return d }
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return full.date(from: text)
    }

    /// The same line always maps to the same ID, so re-reading the file never duplicates.
    static func stableID(_ line: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(line.utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50   // version 5 style
        bytes[8] = (bytes[8] & 0x3F) | 0x80   // RFC 4122 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

/// The chosen file, remembered as an app-scoped, read-only security-scoped bookmark.
@MainActor
enum InboxFile {
    private static let bookmarkKey = "inboxBookmark"
    private static let importedKey = "inboxImportedIDs"
    /// Remembered line IDs; older ones are dropped (lines that old are ignored anyway).
    private static let rememberedLimit = 5_000
    /// Lines older than this are not imported (avoids reviving entries you deleted long ago).
    static let maximumAge: TimeInterval = 14 * 86_400

    static var isSet: Bool { UserDefaults.standard.data(forKey: bookmarkKey) != nil }

    static func choose(_ url: URL) throws {
        let data = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                        includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(data, forKey: bookmarkKey)
    }

    static func forget() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.removeObject(forKey: importedKey)
    }

    static var fileName: String? {
        resolve().map { $0.lastPathComponent }
    }

    private static func resolve() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale, let fresh = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                    includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: bookmarkKey)
        }
        return url
    }

    /// Lines that were not imported yet. Report the saved ones with `markImported`.
    static func readNewLines(now: Date = Date()) -> [InboxLine] {
        guard let url = resolve(), url.startAccessingSecurityScopedResource() else { return [] }
        defer { url.stopAccessingSecurityScopedResource() }
        // iCloud may hold the file as a placeholder; ask for it and read what is there.
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }

        let known = Set(UserDefaults.standard.stringArray(forKey: importedKey) ?? [])
        return InboxParser.parse(text).filter { line in
            guard !known.contains(line.id.uuidString) else { return false }
            let time: Date = switch line {
            case .event(let e): e.time
            case .checkIn(let t, _, _): t
            }
            return now.timeIntervalSince(time) < maximumAge && time <= now.addingTimeInterval(3600)
        }
    }

    /// Each saved line is imported once, ever, even if you delete the entry later.
    static func markImported(_ lines: [InboxLine]) {
        let imported = (UserDefaults.standard.stringArray(forKey: importedKey) ?? []) + lines.map(\.id.uuidString)
        UserDefaults.standard.set(Array(imported.suffix(rememberedLimit)), forKey: importedKey)
    }
}
