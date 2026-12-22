import Charts
import SwiftUI

/// The curve over many days: by hours since starter and by time of day. Seeing both
/// shows whether a bend belongs to the starter or to the time of day.
struct PatternsView: View {
    @Environment(AppModel.self) private var model
    @State private var axis: PatternAxis = .hoursSinceStarter
    @State private var filter = PatternFilter()
    @State private var weekdaysOnly = false
    @State private var curve = PatternCurve.empty(.hoursSinceStarter)
    @State private var effect = EffectWindowEstimate(onset: nil, end: nil, days: 0)
    @State private var explanation: ExplanationFit?

    private var filteredDays: [DayRecord] {
        var f = filter
        f.weekdays = weekdaysOnly ? [2, 3, 4, 5, 6] : nil
        return model.analysis.days.filter(f.matches)
    }

    private var taskKey: String {
        "\(axis.rawValue)|\(filter.hashValue)|\(weekdaysOnly)|\(model.analysis.computedAt.timeIntervalSince1970)"
    }

    var body: some View {
        SectionPage(title: "Patterns", subtitle: "Mean across days. The band is the 90% range across days, not across windows.") {
            controls

            GroupBox {
                if model.isQuietRun {
                    QuietRunNotice().padding(6)
                } else if curve.bins.isEmpty {
                    EmptyHint(title: "Not enough data yet", systemImage: "chart.xyaxis.line",
                              text: "Each point needs at least 2 days. Log your starters for a few days.")
                } else {
                    PatternChart(curve: curve, normalUpper: model.baseline.indexUpper,
                                 effect: axis == .hoursSinceStarter ? effect : nil,
                                 felt: axis == .hoursSinceStarter ? comparison.feltMedianHours : nil)
                        .frame(minHeight: 320)
                        .padding(6)
                    Text("\(curve.days) days in filter").font(.caption).foregroundStyle(.secondary)
                }
            }

            GroupBox("Steady window") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(effect.sentence)
                    Text(comparison.sentence).foregroundStyle(.secondary)
                    Text("Bootstrap over \(effect.days) days with a starter. Range = middle 80% of repetitions.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            GroupBox("What goes with Drift?") {
                VStack(alignment: .leading, spacing: 6) {
                    ExplanationTable(fit: explanation, unitLabel: "Drift points")
                    if let spread = PatternAnalysis.starterTimeSpread(days: filteredDays),
                       spread < PatternAnalysis.minimumStarterSpreadHours {
                        Text("Takt cannot yet separate the starter from the time of day: your starter times vary by less than 30 min. “Hours since starter” and “time of day” say the same thing.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(6)
            }

            DayTypeSummary(days: filteredDays, normalUpper: model.baseline.indexUpper, usualEnd: effect.end?.estimate)
        }
        .task(id: taskKey) { await recompute() }
    }

    private var comparison: WaningComparison {
        PatternAnalysis.waningComparison(days: filteredDays, normalUpper: model.baseline.indexUpper,
                                         measuredEnd: effect.end?.estimate)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Axis", selection: $axis) {
                ForEach(PatternAxis.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 320)
            filters
        }
    }

    private var filters: some View {
        HStack(spacing: 14) {
            Picker("Starter", selection: $filter.starter) {
                Text("All starters").tag(String?.none)
                ForEach(model.starterNames, id: \.self) { Text($0).tag(String?.some($0)) }
            }
            .labelsHidden()
            .fixedSize()
            Picker("Sleep", selection: $filter.sleep) {
                Text("Sleep: any").tag(PatternFilter.Sleep.any)
                Text("under 7 h").tag(PatternFilter.Sleep.under7)
                Text("7 h or more").tag(PatternFilter.Sleep.atLeast7)
            }
            .labelsHidden()
            .fixedSize()
            Picker("Camera", selection: $filter.camera) {
                Text("Camera: any").tag(PatternFilter.Camera.any)
                Text("With camera").tag(PatternFilter.Camera.with)
                Text("Without camera").tag(PatternFilter.Camera.without)
            }
            .labelsHidden()
            .fixedSize()
            Toggle("Weekdays only", isOn: $weekdaysOnly)
        }
    }

    private func recompute() async {
        let days = filteredDays
        let axis = axis
        let upper = model.baseline.indexUpper
        let points = model.analysis.points
        let context = model.analysis.context
        let result = await Task.detached(priority: .userInitiated) {
            let curve = PatternAnalysis.curve(days: days, axis: axis)
            let effect = PatternAnalysis.effectWindow(days: days, normalUpper: upper)
            let dayStarts = Set(days.map(\.day))
            let obs = points.filter { dayStarts.contains(Calendar.current.startOfDay(for: $0.time)) }
                .map { ExplanationModel.Observation(time: $0.time, value: $0.value) }
            let fit = ExplanationModel.fit(target: "index", observations: obs, days: days, context: context)
            return (curve, effect, fit)
        }.value
        curve = result.0
        effect = result.1
        explanation = result.2
    }
}

struct PatternChart: View {
    let curve: PatternCurve
    let normalUpper: Double
    let effect: EffectWindowEstimate?
    let felt: Double?

    var body: some View {
        Chart {
            if let onset = effect?.onset?.estimate, let end = effect?.end?.estimate, onset.isFinite, end.isFinite {
                RectangleMark(xStart: .value("from", onset), xEnd: .value("to", end))
                    .foregroundStyle(Color.beat.opacity(0.07))
            }
            if let end = effect?.end, end.lower.isFinite, end.upper.isFinite {
                RectangleMark(xStart: .value("from", end.lower), xEnd: .value("to", end.upper))
                    .foregroundStyle(Color.drift.opacity(0.10))
            }
            ForEach(curve.bins) { bin in
                AreaMark(x: .value("x", bin.x), yStart: .value("lower", bin.lower), yEnd: .value("upper", bin.upper))
                    .foregroundStyle(Color.beat.opacity(0.15))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("x", bin.x), y: .value("Drift", bin.mean))
                    .foregroundStyle(.beat)
                    .interpolationMethod(.monotone)
            }
            if normalUpper.isFinite {
                RuleMark(y: .value("On-beat range", normalUpper))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(.secondary)
                    .annotation(position: .top, alignment: .leading) {
                        Text("On-beat range").font(.caption2).foregroundStyle(.secondary)
                    }
            }
            if let end = effect?.end?.estimate, end.isFinite {
                RuleMark(x: .value("End", end)).foregroundStyle(.drift)
                    .annotation(position: .top) { Text("measured").font(.caption2) }
            }
            if let felt {
                RuleMark(x: .value("felt", felt))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                    .foregroundStyle(.felt)
                    .annotation(position: .bottom) { Text("felt").font(.caption2) }
            }
        }
        .chartXScale(domain: curve.axis.range)
        .chartXAxisLabel(curve.axis.label)
        .chartYAxisLabel("Drift")
    }
}

struct ExplanationTable: View {
    let fit: ExplanationFit?
    let unitLabel: String

    var body: some View {
        if let fit {
            VStack(alignment: .leading, spacing: 6) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                    GridRow {
                        Text("Factor").bold(); Text("Effect").bold(); Text("90% range").bold(); Text("")
                    }
                    ForEach(fit.terms) { term in
                        GridRow {
                            Text("\(term.factor.label) (\(term.factor.unit))")
                            Text(term.effect.estimate.fmt(2)).monospacedDigit()
                            Text("\(term.effect.lower.fmt(2)) to \(term.effect.upper.fmt(2))").monospacedDigit()
                                .foregroundStyle(.secondary)
                            Text(term.effect.excludesZero ? "clear" : "unclear")
                                .font(.caption)
                                .foregroundStyle(term.effect.excludesZero ? .primary : .secondary)
                        }
                    }
                }
                Text("Linear model over \(fit.n) windows, R² = \(fit.rSquared.fmt(2)). Effect in \(unitLabel), all other factors held equal. Correlation, not cause.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("Needs at least \(ExplanationModel.minimumRows) windows with a starter, a sleep entry and work context.")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct DayTypeSummary: View {
    let days: [DayRecord]
    let normalUpper: Double
    let usualEnd: Double?

    var body: some View {
        let recent = days.suffix(28)
        let types = recent.map { ($0, DayType.classify($0, normalUpper: normalUpper, usualEndHours: usualEnd)) }
            .filter { $0.1 != .unknown }
        GroupBox("Day types (last 4 weeks)") {
            if types.isEmpty {
                Text("No days with enough windows yet.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 18) {
                        ForEach([DayType.good, .typical, .earlyWaning, .scattered], id: \.self) { type in
                            VStack(alignment: .leading) {
                                Text("\(types.filter { $0.1 == type }.count)").font(.title2.bold())
                                Text(type.label).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    HStack(spacing: 3) {
                        ForEach(types, id: \.0.day) { day, type in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(color(type))
                                .frame(width: 14, height: 14)
                                .help("\(day.day.formatted(date: .abbreviated, time: .omitted)): \(type.label)")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
        }
    }

    private func color(_ type: DayType) -> Color {
        switch type {
        case .good: Color.beat.opacity(0.6)
        case .typical: .gray.opacity(0.4)
        case .earlyWaning: Color.drift.opacity(0.5)
        case .scattered: Color.drift.opacity(0.9)
        case .unknown: .clear
        }
    }
}
