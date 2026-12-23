import Foundation

/// "Everything as JSON": what the export writes and the import reads.
struct ExportBundle: Codable, Sendable {
    var exportedAt: Date
    var keyboard: [KeyboardWindow]
    var pointer: [PointerWindow]
    var camera: [CameraWindow]
    var context: [ContextWindow]
    var gaps: [Gap]
    var events: [LogEvent]
    var selfReports: [SelfReport]
    var reactionTests: [ReactionTestResult]
    /// Your beat as of the export. Derived, but part of what Takt keeps.
    var baseline: Baseline?
    var usualStarters: [StarterPreset]
    var reportQuestions: String?

    /// Reads the whole database. Throws instead of leaving a table out: an export that is
    /// quietly incomplete is worse than none.
    init(database: Database, baseline: Baseline, settings: PrivateSettings) throws {
        func all<T: Decodable>(_ type: T.Type, _ table: Database.Table) throws -> [T] {
            try database.fetch(type, from: table, since: .distantPast)
        }
        exportedAt = Date()
        keyboard = try all(KeyboardWindow.self, .windowKeyboard)
        pointer = try all(PointerWindow.self, .windowPointer)
        camera = try all(CameraWindow.self, .windowCamera)
        context = try all(ContextWindow.self, .windowContext)
        gaps = try all(Gap.self, .gap)
        events = try all(LogEvent.self, .event)
        selfReports = try all(SelfReport.self, .selfReport)
        reactionTests = try all(ReactionTestResult.self, .reactionTest)
        self.baseline = baseline.stats.isEmpty ? nil : baseline
        usualStarters = settings.usualStarters
        reportQuestions = settings.reportQuestions.isEmpty ? nil : settings.reportQuestions
    }

    /// Reads an export. A file can be edited by hand, so values the views rely on are checked.
    init(json: Data) throws {
        let decoder = XPCCoding.decoder()
        decoder.dateDecodingStrategy = .iso8601
        self = try decoder.decode(ExportBundle.self, from: json)
        selfReports.removeAll { !(1...5).contains($0.focus) }
        reactionTests.removeAll { !$0.medianMs.isFinite || $0.slowest10Ms?.isFinite == false }
    }

    func json() throws -> Data {
        let encoder = XPCCoding.encoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    var windows: WindowBatch {
        WindowBatch(id: UUID(), created: exportedAt, keyboard: keyboard, pointer: pointer,
                    camera: camera, gaps: gaps, activity: context)
    }
}
