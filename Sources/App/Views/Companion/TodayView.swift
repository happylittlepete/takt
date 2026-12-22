import Charts
import SwiftUI

/// The day at a glance: Drift over clock time, starters, gaps, entries, and the
/// estimated steady window after the last starter.
struct TodayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SectionPage(title: "Today", subtitle: Date().formatted(date: .complete, time: .omitted)) {
            Text(model.isQuietRun ? "Collecting during the quiet run: \(model.todayPoints.count) windows today." : model.todaySentence)
                .font(.title3)
                .fixedSize(horizontal: false, vertical: true)

            if !model.isQuietRun, let window = model.todayEffectWindow {
                Label(effectText(window), systemImage: "clock.badge.checkmark")
                    .foregroundStyle(.secondary)
            }

            GroupBox {
                if model.isQuietRun {
                    QuietRunNotice().padding(6)
                } else {
                    TodayIndexChart(
                        points: model.todayPoints, gaps: model.todayGaps, starters: model.todayStarters,
                        events: model.todayEvents.filter { $0.kind != .starter },
                        normalUpper: model.baseline.indexUpper, effect: model.todayEffectWindow)
                        .frame(minHeight: 300)
                        .padding(6)
                }
            }

            if !model.isQuietRun, let point = model.todayPoints.last, point.families?.isEmpty == false {
                GroupBox("What Drift is made of, \(point.time.formatted(date: .omitted, time: .shortened))") {
                    DriftParts(point: point)
                        .padding(6)
                }
            }

            if !model.todaySelfReports.isEmpty || !model.todayReactionTests.isEmpty {
                GroupBox("Check-ins and reaction checks") {
                    SelfReportStrip(reports: model.todaySelfReports, tests: model.todayReactionTests)
                        .frame(height: 120)
                        .padding(6)
                }
            }

            HStack(alignment: .top, spacing: 16) {
                GroupBox("Entries today") {
                    TodayEntries()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                }
                GroupBox("Gaps today") {
                    GapList(gaps: model.todayGaps)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                }
            }

            BaselineInfo(baseline: model.baseline)
        }
    }

    private func effectText(_ w: (onset: Date, end: Date, endLower: Date?, endUpper: Date?)) -> String {
        let f = Date.FormatStyle(date: .omitted, time: .shortened)
        var text = "Estimated steady window today: \(w.onset.formatted(f)) to \(w.end.formatted(f))"
        if let lo = w.endLower, let hi = w.endUpper {
            text += " (likely ends \(lo.formatted(f))–\(hi.formatted(f)))"
        }
        return text
    }
}

/// The latest window, split into its families: how far each is from your beat.
struct DriftParts: View {
    let point: IndexPoint

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(FeatureFamily.allCases.filter { point.families?[$0] != nil }, id: \.self) { family in
                let value = point.families?[family] ?? 0
                GridRow {
                    Text(family.label).font(.callout)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary)
                            Capsule().fill(.beat).frame(width: max(4, geo.size.width * min(1, value / DriftIndex.zCap)))
                        }
                    }
                    .frame(height: 6)
                    Text(value.fmt()).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            GridRow {
                Text("0 = on your beat. Every part counts equally until your check-ins say otherwise.")
                    .font(.caption).foregroundStyle(.secondary)
                    .gridCellColumns(3)
            }
        }
    }
}

struct TodayIndexChart: View {
    let points: [IndexPoint]
    let gaps: [Gap]
    let starters: [Starter]
    let events: [LogEvent]
    let normalUpper: Double
    let effect: (onset: Date, end: Date, endLower: Date?, endUpper: Date?)?

    var body: some View {
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(6 * 3600)
        let end = start.addingTimeInterval(18 * 3600)
        let top = max(3, (points.map(\.value).max() ?? 0) * 1.1, normalUpper.isFinite ? normalUpper * 1.5 : 0)

        if points.isEmpty && gaps.isEmpty && starters.isEmpty {
            EmptyHint(title: "No windows yet today", systemImage: "clock",
                      text: "Windows close every 15 minutes. Entries from the menu bar show up here right away.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
            Chart {
                if let effect {
                    RectangleMark(xStart: .value("from", effect.onset), xEnd: .value("to", effect.end))
                        .foregroundStyle(Color.beat.opacity(0.08))
                    if let lo = effect.endLower, let hi = effect.endUpper {
                        RectangleMark(xStart: .value("from", lo), xEnd: .value("to", hi))
                            .foregroundStyle(Color.beat.opacity(0.05))
                    }
                }
                if normalUpper.isFinite {
                    RectangleMark(xStart: .value("from", start), xEnd: .value("to", end),
                                  yStart: .value("0", 0), yEnd: .value("On beat", normalUpper))
                        .foregroundStyle(.secondary.opacity(0.08))
                }
                ForEach(gaps) { gap in
                    RectangleMark(xStart: .value("from", max(gap.start, start)),
                                  xEnd: .value("to", min(gap.end, end)))
                        .foregroundStyle(Hatch.style)
                }
                ForEach(points) { point in
                    LineMark(x: .value("Time", point.time), y: .value("Drift", point.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(.beat)
                    PointMark(x: .value("Time", point.time), y: .value("Drift", point.value))
                        .symbolSize(14)
                        .foregroundStyle(normalUpper.isFinite && point.value > normalUpper ? Color.drift : Color.beat)
                }
                ForEach(StarterGroup.build(starters)) { start in
                    RuleMark(x: .value("Starter", start.time))
                        .foregroundStyle(.primary.opacity(0.6))
                        .annotation(position: .top, alignment: .leading) {
                            Label(start.label, systemImage: EventKind.starter.symbol)
                                .font(.caption2)
                        }
                }
                ForEach(events) { event in
                    PointMark(x: .value("Time", event.time), y: .value("Drift", top * 0.95))
                        .symbol { Image(systemName: event.kind.symbol).font(.caption2).foregroundStyle(.felt) }
                }
            }
            .chartXScale(domain: start...end)
            .chartYScale(domain: 0...top)
            .chartYAxisLabel("Drift")
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 2)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour())
                }
            }
            Text("Light band: on-beat range · tinted area: estimated steady window · grey hatching: gaps (never counted as inactivity)")
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Diagonal hatching for gaps.
@MainActor
enum Hatch {
    static var style: some ShapeStyle {
        ImagePaint(image: Image(nsImage: image), scale: 1).opacity(0.5)
    }

    static let image: NSImage = {
        let size = NSSize(width: 8, height: 8)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.gray.withAlphaComponent(0.12).setFill()
        NSRect(origin: .zero, size: size).fill()
        NSColor.gray.withAlphaComponent(0.45).setStroke()
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 0, y: 0)); path.line(to: NSPoint(x: 8, y: 8))
        path.move(to: NSPoint(x: -4, y: 4)); path.line(to: NSPoint(x: 4, y: 12))
        path.move(to: NSPoint(x: 4, y: -4)); path.line(to: NSPoint(x: 12, y: 4))
        path.lineWidth = 1
        path.stroke()
        img.unlockFocus()
        return img
    }()
}

struct SelfReportStrip: View {
    let reports: [SelfReport]
    let tests: [ReactionTestResult]

    var body: some View {
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(6 * 3600)
        Chart {
            ForEach(reports) { r in
                PointMark(x: .value("Time", r.time), y: .value("Value", r.focus))
                    .foregroundStyle(by: .value("Kind", "Focus"))
                if let restless = r.restlessness {
                    PointMark(x: .value("Time", r.time), y: .value("Value", restless))
                        .foregroundStyle(by: .value("Kind", "Restlessness"))
                        .symbol(.diamond)
                }
            }
            ForEach(tests) { t in
                PointMark(x: .value("Time", t.time), y: .value("Value", 5))
                    .symbol(.triangle)
                    .foregroundStyle(by: .value("Kind", "PVT"))
                    .annotation(position: .bottom) {
                        Text(t.lapses.map { "\($0) slow" } ?? "\(Int(t.medianMs)) ms").font(.caption2)
                    }
            }
        }
        .chartXScale(domain: start...start.addingTimeInterval(18 * 3600))
        .chartYScale(domain: 0.5...5.5)
        .chartYAxis { AxisMarks(values: [1, 3, 5]) }
    }
}

struct TodayEntries: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let events = model.todayEvents
        if events.isEmpty {
            Text("Nothing logged yet.").foregroundStyle(.secondary).font(.callout)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(events) { e in
                    HStack {
                        Image(systemName: e.kind.symbol).frame(width: 18)
                        Text(e.title)
                        Spacer()
                        Text(e.time.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
        }
    }
}

struct GapList: View {
    let gaps: [Gap]

    var body: some View {
        let relevant = gaps.filter { $0.end.timeIntervalSince($0.start) >= 60 }.sorted { $0.start < $1.start }
        if relevant.isEmpty {
            Text("No gaps.").foregroundStyle(.secondary).font(.callout)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(relevant) { gap in
                    HStack {
                        Text(gap.reason.label)
                        Spacer()
                        Text("\(gap.start.formatted(date: .omitted, time: .shortened)) · \(duration(gap))")
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
        }
    }

    private func duration(_ gap: Gap) -> String {
        let minutes = Int(gap.end.timeIntervalSince(gap.start) / 60)
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }
}

struct BaselineInfo: View {
    let baseline: Baseline

    var body: some View {
        GroupBox("Your beat") {
            VStack(alignment: .leading, spacing: 4) {
                if baseline.stats.isEmpty {
                    Text("No beat yet. Takt needs at least 8 windows per device and app category.")
                } else {
                    HStack(spacing: 8) {
                        TickProgress(value: min(baseline.afterStarterGroups.count, 12),
                                     total: min(baseline.stats.count, 12))
                        Text("\(baseline.afterStarterGroups.count) of \(baseline.stats.count) contexts have found their beat")
                    }
                    Text("Computed \(baseline.computedAt.formatted(date: .abbreviated, time: .shortened)) from \(baseline.stats.count) groups, \(baseline.afterStarterGroups.count) of them with windows 1–4 h after a starter.")
                    if !baseline.learningGroups.isEmpty {
                        Text("\(baseline.learningGroups.count) groups still finding their beat (based on all windows from the last 14 days).")
                    }
                    if !baseline.weights.isEmpty {
                        Text("Weights adjusted using reaction checks and check-ins (\(baseline.weights.count) features).")
                    }
                }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
