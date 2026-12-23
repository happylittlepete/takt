import AppKit
import UniformTypeIdentifiers

/// Export only on explicit request, only through the save panel
/// (sandbox: user-selected read/write).
@MainActor
enum Exporter {
    static func exportJSON(_ json: Data) {
        save(json, suggestedName: "takt-export-\(Date().formatted(.iso8601.year().month().day())).json", type: .json)
    }

    /// Drift is scored against your current beat, so only the analysis window
    /// (the last `AppModel.analysisLookbackDays`) is exported, and the file says so.
    static func exportCSV(points: [IndexPoint]) {
        let formatter = ISO8601DateFormatter()
        let day = Date.ISO8601FormatStyle().year().month().day()
        let from = points.map(\.time).min() ?? Date()
        let to = points.map(\.time).max() ?? Date()
        var lines = [
            "# Takt Drift, \(from.formatted(day)) to \(to.formatted(day)), scored against your beat as of export",
            "time,drift,sources," + FeatureFamily.allCases.map(\.rawValue).joined(separator: ","),
        ]
        for point in points {
            let families = FeatureFamily.allCases.map { point.families?[$0].map { "\($0)" } ?? "" }
            lines.append(([formatter.string(from: point.time), "\(point.value)", "\(point.sources)"] + families)
                .joined(separator: ","))
        }
        save(Data(lines.joined(separator: "\n").utf8),
             suggestedName: "takt-drift-\(from.formatted(day))-to-\(to.formatted(day)).csv",
             type: .commaSeparatedText)
    }

    static func exportPDF(_ data: Data, suggestedName: String) {
        save(data, suggestedName: suggestedName, type: .pdf)
    }

    private static func save(_ data: Data, suggestedName: String, type: UTType) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
