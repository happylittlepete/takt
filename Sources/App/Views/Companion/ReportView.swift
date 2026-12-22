import Charts
import SwiftUI

/// PDF summary generated on this Mac, to keep or to share. Saved only via the save panel.
struct ReportView: View {
    @Environment(AppModel.self) private var model
    @State private var weeks = 2
    @State private var curve = PatternCurve.empty(.hoursSinceStarter)
    @State private var effect = EffectWindowEstimate(onset: nil, end: nil, days: 0)
    /// Free text printed on page 1. Kept on this Mac only.
    @AppStorage(AppModel.reportQuestionsKey) private var questions = ""

    private var data: ReportData {
        ReportData.make(model: model, weeks: weeks, curve: curve, effect: effect, questions: questions)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Period", selection: $weeks) {
                    Text("2 weeks").tag(2)
                    Text("4 weeks").tag(4)
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                Spacer()
                Button {
                    let pdf = ReportRenderer.pdf(data)
                    Exporter.exportPDF(pdf, suggestedName: "takt-summary-\(Date().formatted(.iso8601.year().month().day())).pdf")
                } label: {
                    Label("Save as PDF …", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(16)
            VStack(alignment: .leading, spacing: 4) {
                Text("My questions").font(.headline)
                TextEditor(text: $questions)
                    .font(.body)
                    .frame(height: 64)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                Text("Printed on page 1. Up to about 5 lines fit.").font(.caption).foregroundStyle(.secondary)
            }
            .padding([.horizontal, .bottom], 16)
            Divider()
            ScrollView {
                VStack(spacing: 24) {
                    ForEach(0..<ReportRenderer.pageCount, id: \.self) { index in
                        ReportPage(data: data, index: index)
                            .frame(width: ReportRenderer.pageSize.width, height: ReportRenderer.pageSize.height)
                            .background(.white)
                            .environment(\.colorScheme, .light)
                            .shadow(radius: 3)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .background(Color(nsColor: .underPageBackgroundColor))
        }
        .navigationTitle("Report")
        .task(id: "\(weeks)|\(model.analysis.computedAt.timeIntervalSince1970)") {
            let days = ReportData.days(model: model, weeks: weeks)
            let upper = model.baseline.indexUpper
            let r = await Task.detached(priority: .userInitiated) {
                (PatternAnalysis.curve(days: days, axis: .hoursSinceStarter),
                 PatternAnalysis.effectWindow(days: days, normalUpper: upper))
            }.value
            curve = r.0
            effect = r.1
        }
    }
}

struct ReportData {
    var from: Date
    var to: Date
    var days: [DayRecord]
    var curve: PatternCurve
    var effect: EffectWindowEstimate
    var waning: WaningComparison
    var normalUpper: Double
    var tests: [ReactionTestResult]
    var reports: [SelfReport]
    var routines: [Routine]
    var tracking: TrackingCheck
    var questions: String

    @MainActor
    static func days(model: AppModel, weeks: Int) -> [DayRecord] {
        let from = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-Double(weeks * 7 - 1) * 86_400)
        return model.analysis.days.filter { $0.day >= from }
    }

    @MainActor
    static func make(model: AppModel, weeks: Int, curve: PatternCurve, effect: EffectWindowEstimate,
                     questions: String = "") -> ReportData {
        let days = days(model: model, weeks: weeks)
        let from = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-Double(weeks * 7 - 1) * 86_400)
        return ReportData(
            from: from, to: Date(), days: days, curve: curve, effect: effect,
            waning: PatternAnalysis.waningComparison(days: days, normalUpper: model.baseline.indexUpper,
                                                     measuredEnd: effect.end?.estimate),
            normalUpper: model.baseline.indexUpper,
            tests: model.reactionTests.filter { $0.time >= from && $0.isPVT },
            reports: model.selfReports.filter { $0.time >= from },
            routines: RoutineBuilder.build(starters: model.starters),
            tracking: model.analysis.tracking,
            questions: questions)
    }

    var starterDays: [DayRecord] { days.filter(\.hasStarter) }

    /// Page 1 in three sentences: when the steady window ends, how that matches
    /// what you felt, and whether Takt tracks you at all.
    var answer: [String] {
        func h(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }
        var lines: [String] = []
        if effect.anchor == .clock {
            lines.append("Drift rose at the same clock time whatever the starter time, so Takt cannot tie it to the starter.")
        } else if let end = effect.end, end.isFinite {
            lines.append("On \(effect.days) days with a starter, typing stayed on beat until about \(h(end.estimate)) h after the starter (likely \(h(end.lower)) to \(h(end.upper)) h).")
        } else {
            lines.append("Not enough days with a starter to say when typing drifts after a starter (\(starterDays.count) so far).")
        }
        if let felt = waning.feltMedianHours {
            if let measured = waning.measuredEndHours {
                let delta = measured - felt
                let relation = abs(delta) < 0.5 ? "about when typing drifted"
                    : "\(h(abs(delta))) h \(delta > 0 ? "before" : "after") typing drifted"
                lines.append("I noticed it fading after about \(h(felt)) h, \(relation).")
            } else {
                lines.append("I noticed it fading after about \(h(felt)) h.")
            }
        } else {
            lines.append("I did not log when I noticed it fading.")
        }
        switch tracking.verdict {
        case .tracks:
            lines.append("Typing drift agreed with my reaction checks and check-ins, so these numbers mean something for me.")
        case .doesNotTrack:
            lines.append("Typing drift did not agree with my reaction checks and check-ins, so read the numbers above with caution.")
        case .unclear:
            lines.append("Whether typing drift reflects how I feel is not yet clear (too few check-ins).")
        }
        return lines
    }
}

@MainActor
enum ReportRenderer {
    static let pageSize = CGSize(width: 595, height: 842)   // A4 in points
    static let pageCount = 2

    static func pdf(_ data: ReportData) -> Data {
        let output = NSMutableData()
        var box = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: output as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        for index in 0..<pageCount {
            let page = ReportPage(data: data, index: index)
                .frame(width: pageSize.width, height: pageSize.height)
                .background(.white)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: page)
            renderer.proposedSize = ProposedViewSize(pageSize)
            renderer.render { _, draw in
                context.beginPDFPage(nil)
                draw(context)
                context.endPDFPage()
            }
        }
        context.closePDF()
        return output as Data
    }
}

struct ReportPage: View {
    let data: ReportData
    let index: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if index == 0 { pageOne } else { pageTwo }
            Spacer(minLength: 0)
            Text("Takt · created on this Mac · A tool for self-observation. No diagnosis, no advice. Page \(index + 1) of \(ReportRenderer.pageCount)")
                .font(.system(size: 7)).foregroundStyle(.gray)
        }
        .padding(36)
        .foregroundStyle(.black)
        .font(.system(size: 9))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Takt summary").font(.system(size: 16, weight: .bold))
            Text("\(data.from.formatted(date: .long, time: .omitted)) to \(data.to.formatted(date: .long, time: .omitted)) · \(data.days.count) days with data, \(data.starterDays.count) with a starter")
                .foregroundStyle(.gray)
        }
    }

    @ViewBuilder private var pageOne: some View {
        block("In three sentences") {
            ForEach(Array(data.answer.enumerated()), id: \.offset) { _, line in
                Text(line).font(.system(size: 10.5))
            }
        }
        if let current = data.routines.last {
            block("Routine") {
                Text(current.label + (data.routines.count > 1
                    ? " · before: " + data.routines.dropLast().suffix(2).map(\.name).joined(separator: ", ")
                    : ""))
            }
        }
        if !data.questions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            block("My questions") {
                Text(data.questions).lineLimit(6)
            }
        }
        block("Steady window estimate") {
            Text(data.effect.sentence)
            Text(data.waning.sentence)
        }
        block("Drift by hours since starter") {
            if data.curve.bins.isEmpty {
                Text("Not enough data for a curve.").foregroundStyle(.gray)
            } else {
                PatternChart(curve: data.curve, normalUpper: data.normalUpper, effect: data.effect,
                             felt: data.waning.feltMedianHours)
                    .frame(height: 170)
                Text("Line = mean across days, band = 90% range across days, dashed = upper edge of your on-beat range.")
                    .foregroundStyle(.gray)
            }
        }
        block("Starter times") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 2) {
                GridRow { Text("Day").bold(); Text("Time").bold(); Text("Starter").bold() }
                ForEach(data.days.suffix(14)) { day in
                    GridRow {
                        Text(day.day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                        if let start = StarterGroup.build(day.starters).first {
                            Text(start.time.formatted(date: .omitted, time: .shortened))
                            Text(start.label)
                        } else {
                            Text(day.noStarter ? "none" : "–").foregroundStyle(.gray)
                            Text("")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var pageTwo: some View {
        block("Daily overview") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                GridRow {
                    Text("Day").bold(); Text("Drift avg").bold(); Text("Drifting").bold(); Text("Focus avg").bold()
                    Text("Slow responses").bold(); Text("Fade felt").bold(); Text("Sleep").bold()
                }
                ForEach(data.days.suffix(28)) { day in
                    GridRow {
                        Text(day.day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                        Text(day.points.isEmpty ? "–" : day.meanIndex.fmt(2))
                        Text(elevated(day))
                        Text(day.focusMean.map { $0.fmt(1) } ?? "–")
                        Text(day.pvtLapses.map { $0.fmt(1) } ?? "–")
                        Text(day.waningFeltHours.map { "after \($0.fmt(1)) h" } ?? "–")
                        Text(day.sleepHours.map { "\($0.fmt(1)) h" }
                             ?? day.macRestHours.map { "≤ \($0.fmt(1)) h*" } ?? "–")
                    }
                }
            }
        }
        block("Reaction checks") {
            if data.tests.isEmpty {
                Text("No PVT measurements in this period.").foregroundStyle(.gray)
            } else {
                let lapses = data.tests.compactMap(\.lapses).map(Double.init)
                Text("\(data.tests.count) checks · median reaction time \(Int(RobustStats.median(data.tests.map(\.medianMs)))) ms · slow responses (> 500 ms) average \(RobustStats.mean(lapses).fmt(1)) per check")
                Chart(data.tests) { t in
                    PointMark(x: .value("Time", t.time), y: .value("Slow responses", t.lapses ?? 0))
                }
                .frame(height: 100)
                .chartYAxisLabel("Slow responses")
            }
        }
        block("Check-ins") {
            if data.reports.isEmpty {
                Text("No entries in this period.").foregroundStyle(.gray)
            } else {
                let focus = data.reports.map { Double($0.focus) }
                let restless = data.reports.compactMap(\.restlessness).map(Double.init)
                Text("\(data.reports.count) entries · focus averages \(RobustStats.mean(focus).fmt(1)) of 5"
                     + (restless.isEmpty ? "" : " · restlessness averages \(RobustStats.mean(restless).fmt(1)) of 5"))
            }
        }
        block("Does Takt track me?") {
            Text("\(data.tracking.title). \(data.tracking.sentence)")
        }
        block("Method") {
            Text("* Sleep marked ≤ is the Mac rest window: last use in the evening to first use in the morning, an upper bound, not measured sleep.")
                .foregroundStyle(.gray)
            Text("Drift measures how far your typing rhythm, corrections, touchpad or mouse movement, app switching and (if the camera is on) looking away deviate from your own beat, only in the less-steady direction. Your beat = windows 1–4 h after a starter over the last 14 days. No key codes, text or images are stored. Everything is computed on this Mac, without network.")
                .foregroundStyle(.gray)
        }
        block("What this is not") {
            Text("Not a diagnosis, not advice, not a medical device, not validated. That typing rhythm follows how you start the day is a hypothesis, checked here only against my own reaction checks and check-ins. Correlation, not cause.")
                .foregroundStyle(.gray)
        }
    }

    private func elevated(_ day: DayRecord) -> String {
        guard !day.points.isEmpty, data.normalUpper.isFinite else { return "–" }
        let share = Double(day.points.filter { $0.value > data.normalUpper }.count) / Double(day.points.count)
        return "\(Int((share * 100).rounded()))%"
    }

    private func block<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11, weight: .semibold))
            content()
        }
    }
}
