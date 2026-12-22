import Charts
import SwiftUI

/// Compare two groups of days, with an honest note on how many days it takes.
struct ExperimentsView: View {
    @Environment(AppModel.self) private var model
    @State private var setup = ExperimentSetup()
    @State private var result: ExperimentResult?

    private var taskKey: String {
        "\(setup.hashValue)|\(model.analysis.computedAt.timeIntervalSince1970)"
    }

    var body: some View {
        SectionPage(title: "Experiments", subtitle: "Compare two groups of days. The difference comes with a 90% range (bootstrap across days).") {
            Form {
                Picker("Comparison", selection: $setup.preset) {
                    ForEach(ExperimentPreset.allCases) { Text($0.label).tag($0) }
                }
                Picker("Measure", selection: $setup.outcome) {
                    ForEach(ExperimentOutcome.allCases) { Text($0.label).tag($0) }
                }
                switch setup.preset {
                case .starterTime:
                    Stepper("Cutoff: \(clock(setup.starterSplitHour))", value: $setup.starterSplitHour, in: 5...14, step: 0.25)
                case .dateRanges:
                    DatePicker("Period A from", selection: lowerBinding(\.rangeA), displayedComponents: .date)
                    DatePicker("to", selection: upperBinding(\.rangeA), displayedComponents: .date)
                    DatePicker("Period B from", selection: lowerBinding(\.rangeB), displayedComponents: .date)
                    DatePicker("to", selection: upperBinding(\.rangeB), displayedComponents: .date)
                case .routines:
                    let routines = RoutineBuilder.build(starters: model.starters)
                    if routines.count < 2 {
                        Text("Only one routine so far. A new starter or amount counts once it holds for \(RoutineBuilder.minimumDays) logged days.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(routines.suffix(4)) { routine in
                            LabeledContent(routine.label, value: "\(routine.loggedDays) logged days")
                        }
                    }
                default:
                    EmptyView()
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: 560)

            if let result {
                GroupBox("Result") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(result.sentence(outcome: setup.outcome)).font(.title3)
                            .fixedSize(horizontal: false, vertical: true)
                        ExperimentChart(result: result)
                            .frame(height: 180)
                        Text("One point per day. \(result.valuesA.count) days “\(result.labelA)”, \(result.valuesB.count) days “\(result.labelB)”.")
                            .font(.caption).foregroundStyle(.secondary)
                        if setup.preset == .starter {
                            Text("Only days you logged as “No starter today” count. Never skip something you rely on just for a comparison.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }
        }
        .onAppear { if model.isDemo { setup.preset = .routines } }
        .task(id: taskKey) {
            let days = model.analysis.days, upper = model.baseline.indexUpper
            var prepared = setup
            prepared.routines = RoutineBuilder.build(starters: model.starters)
            let runSetup = prepared
            result = await Task.detached(priority: .userInitiated) {
                Experiments.run(runSetup, days: days, normalUpper: upper)
            }.value
        }
    }

    private func clock(_ h: Double) -> String {
        String(format: "%02d:%02d", Int(h), Int((h - Double(Int(h))) * 60))
    }

    private func lowerBinding(_ path: WritableKeyPath<ExperimentSetup, ClosedRange<Date>>) -> Binding<Date> {
        Binding(get: { setup[keyPath: path].lowerBound },
                set: { setup[keyPath: path] = min($0, setup[keyPath: path].upperBound)...setup[keyPath: path].upperBound })
    }

    private func upperBinding(_ path: WritableKeyPath<ExperimentSetup, ClosedRange<Date>>) -> Binding<Date> {
        Binding(get: { setup[keyPath: path].upperBound },
                set: { setup[keyPath: path] = setup[keyPath: path].lowerBound...max($0, setup[keyPath: path].lowerBound) })
    }
}

struct ExperimentChart: View {
    let result: ExperimentResult

    var body: some View {
        Chart {
            ForEach(Array(result.valuesA.enumerated()), id: \.offset) { _, v in
                PointMark(x: .value("Value", v), y: .value("Group", result.labelA))
                    .opacity(0.5)
            }
            ForEach(Array(result.valuesB.enumerated()), id: \.offset) { _, v in
                PointMark(x: .value("Value", v), y: .value("Group", result.labelB))
                    .opacity(0.5)
                    .foregroundStyle(.felt)
            }
            if result.meanA.isFinite {
                PointMark(x: .value("Mean", result.meanA), y: .value("Group", result.labelA))
                    .symbol(.diamond)
                    .symbolSize(220)
                    .foregroundStyle(.beat)
                    .annotation(position: .top) { Text("Mean \(result.meanA.fmt(2))").font(.caption2) }
            }
            if result.meanB.isFinite {
                PointMark(x: .value("Mean", result.meanB), y: .value("Group", result.labelB))
                    .symbol(.diamond)
                    .symbolSize(220)
                    .foregroundStyle(.felt)
                    .annotation(position: .top) { Text("Mean \(result.meanB.fmt(2))").font(.caption2) }
            }
        }
    }
}
