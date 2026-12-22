import Charts
import SwiftUI

/// Small per-feature curves with one sentence each, so Drift is no black box.
struct SignalsView: View {
    @Environment(AppModel.self) private var model
    @State private var expanded: String?
    @State private var fits: [String: ExplanationFit] = [:]

    private var signals: [SignalSeries] { model.analysis.signals }

    var body: some View {
        SectionPage(title: "Signals",
                    subtitle: "Daily median of the distance from your beat (0 = as usual, light band = ±1)") {
            TrackingCard(check: model.analysis.tracking,
                         starterSpreadHours: PatternAnalysis.starterTimeSpread(days: model.analysis.days))
            if signals.isEmpty {
                EmptyHint(title: "No features yet", systemImage: "waveform.path.ecg",
                          text: "Once the sensor agent delivers its first 15-minute windows, the individual features appear here.")
            }
            ForEach(FeatureSource.allCases, id: \.self) { source in
                let index = signals.filter { $0.info.source == source && $0.info.role == .index }
                if !index.isEmpty {
                    Text(source.label).font(.title2.bold()).padding(.top, 6)
                    grid(index)
                }
            }
            let tempo = signals.filter { $0.info.role == .tempo }
            if !tempo.isEmpty {
                Text("Tempo (not in Drift)").font(.title2.bold()).padding(.top, 6)
                Text("Faster is not steadier. Tempo is kept out of Drift.")
                    .foregroundStyle(.secondary)
                grid(tempo)
            }
            let covariates = signals.filter { $0.info.role == .covariate }
            if !covariates.isEmpty {
                Text("Posture and work context (not in Drift)").font(.title2.bold()).padding(.top, 6)
                grid(covariates)
            }
        }
    }

    private func grid(_ items: [SignalSeries]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
            ForEach(items) { series in
                SignalCard(series: series, expanded: expanded == series.id, fit: fits[series.id]) {
                    toggle(series)
                }
            }
        }
    }

    private func toggle(_ series: SignalSeries) {
        if expanded == series.id { expanded = nil; return }
        expanded = series.id
        guard fits[series.id] == nil else { return }
        let rows = model.analysis.rows, baseline = model.baseline
        let days = model.analysis.days, context = model.analysis.context
        let key = series.id
        Task {
            let fit = await Task.detached(priority: .userInitiated) {
                ExplanationModel.fit(target: key,
                                     observations: SignalBuilder.observations(feature: key, rows: rows, baseline: baseline),
                                     days: days, context: context)
            }.value
            if let fit { fits[key] = fit }
        }
    }
}

struct SignalCard: View {
    let series: SignalSeries
    let expanded: Bool
    let fit: ExplanationFit?
    var onToggle: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(series.info.label).font(.headline)
                    Spacer()
                    statusBadge
                }
                Chart {
                    RectangleMark(yStart: .value("−1", -1), yEnd: .value("+1", 1))
                        .foregroundStyle(.secondary.opacity(0.1))
                    RuleMark(y: .value("0", 0)).foregroundStyle(.secondary.opacity(0.4))
                    ForEach(series.days.filter { $0.z.isFinite }) { day in
                        LineMark(x: .value("Day", day.day), y: .value("z", max(-4, min(4, day.z))))
                            .interpolationMethod(.monotone)
                        PointMark(x: .value("Day", day.day), y: .value("z", max(-4, min(4, day.z))))
                            .symbolSize(10)
                    }
                }
                .chartYScale(domain: -4...4)
                .chartYAxis(.hidden)
                .frame(height: 70)

                Text(series.info.explanation).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    if let last = series.days.last {
                        Text("Latest: \(last.value.fmt(series.info.unit == "%" ? 2 : 1)) \(series.info.unit)")
                            .font(.caption).monospacedDigit()
                    }
                    if let shift = series.recentShift {
                        Text(shiftText(shift)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if series.info.role == .index, series.weight != 1 {
                        Text("Weight \(series.weight.fmt(2))").font(.caption).foregroundStyle(.secondary)
                    }
                    Button(expanded ? "Less" : "Relationships") { onToggle() }
                        .buttonStyle(.link).font(.caption)
                }
                if expanded {
                    ExplanationTable(fit: fit, unitLabel: "Distance units (z)")
                }
            }
            .padding(4)
        }
    }

    private var statusBadge: some View {
        let (text, color): (String, Color) = switch series.status {
        case .noBaseline: ("No beat yet", .gray)
        case .learning: ("Finding your beat", .felt)
        case .ready: ("Beat found", .beat)
        }
        return Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .help(series.status.label)
    }

    private func shiftText(_ shift: Double) -> String {
        if abs(shift) < 0.3 { return "· last 7 days as before" }
        return shift > 0 ? "· last 7 days drifting" : "· last 7 days steadier"
    }
}

/// "Does Takt track you?" — the honest answer, at the top of Signals.
struct TrackingCard: View {
    @Environment(AppModel.self) private var model
    let check: TrackingCheck
    /// Robust spread of starter times, hours; nil when there are too few starters.
    let starterSpreadHours: Double?

    private var symbol: String {
        switch check.verdict {
        case .tracks: "checkmark.circle"
        case .unclear: "questionmark.circle"
        case .doesNotTrack: "xmark.circle"
        }
    }

    private var tint: Color {
        switch check.verdict {
        case .tracks: .beat
        case .unclear: .secondary
        case .doesNotTrack: .drift
        }
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Label(check.title, systemImage: symbol)
                    .font(.headline)
                    .foregroundStyle(tint)
                Text(check.sentence)
                    .fixedSize(horizontal: false, vertical: true)
                if check.verdict == .unclear, check.checkInsNeeded > 0 {
                    TickProgress(value: min(check.pairs, TrackingVerdict.minimumPairs),
                                 total: TrackingVerdict.minimumPairs, tint: .felt)
                }
                if check.verdict == .doesNotTrack {
                    let off = SensorSettings(keyboard: false, pointer: false, appSwitches: false)
                    HStack {
                        Text("Passive capture is not telling you much. You can switch it off and keep logging by hand.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if model.sensors == off {
                            Text("Capture is off").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button("Switch off capture") { Task { await model.setSensors(off) } }
                        }
                    }
                }
                if let spread = starterSpreadHours, spread < PatternAnalysis.minimumStarterSpreadHours {
                    Text("Your starter times vary by less than 30 min, so Takt cannot yet separate the starter from the time of day.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Does Takt track you?")
        }
        .padding(.bottom, 6)
    }
}
