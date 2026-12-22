import SwiftUI

/// One row of the log.
enum LogItem: Identifiable, Hashable {
    case event(LogEvent)
    case report(SelfReport)
    case test(ReactionTestResult)
    case gap(Gap)

    var id: UUID {
        switch self {
        case .event(let e): e.id
        case .report(let r): r.id
        case .test(let t): t.id
        case .gap(let g): g.id
        }
    }

    var time: Date {
        switch self {
        case .event(let e): e.time
        case .report(let r): r.time
        case .test(let t): t.time
        case .gap(let g): g.start
        }
    }

    var symbol: String {
        switch self {
        case .event(let e): e.kind.symbol
        case .report: "face.smiling"
        case .test: "timer"
        case .gap: "circle.dashed"
        }
    }

    var title: String {
        switch self {
        case .event(let e):
            return e.title
        case .report(let r):
            var parts = ["Focus \(r.focus)"]
            if let x = r.restlessness { parts.append("Restlessness \(x)") }
            if let x = r.mood { parts.append("Mood \(x)") }
            return parts.joined(separator: " · ")
        case .test(let t):
            if t.isPVT {
                return "PVT: median \(Int(t.medianMs)) ms · \(t.lapses ?? 0) slow responses · slowest 10% \(Int(t.slowest10Ms ?? 0)) ms"
            }
            return "Reaction check: median \(Int(t.medianMs)) ms"
        case .gap(let g):
            let minutes = Int(g.end.timeIntervalSince(g.start) / 60)
            return "Gap: \(g.reason.label) (\(minutes) min)"
        }
    }

    var note: String? {
        switch self {
        case .event(let e): e.note
        case .report(let r): r.note
        default: nil
        }
    }

    var kindFilter: LogView.Filter {
        switch self {
        case .event(let e): e.kind == .starter ? .starters : .events
        case .report: .reports
        case .test: .tests
        case .gap: .gaps
        }
    }
}

/// All entries in chronological order. Every entry can be edited, moved or deleted.
struct LogView: View {
    @Environment(AppModel.self) private var model
    @State private var filter: Filter = .all
    @State private var editingEvent: LogEvent?
    @State private var editingReport: SelfReport?
    @State private var confirmDelete: LogItem?

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", starters = "Starters", events = "Events", reports = "Check-ins", tests = "Reaction checks", gaps = "Gaps"
        var id: String { rawValue }
    }

    private var items: [LogItem] {
        let all: [LogItem] = model.events.map(LogItem.event) + model.selfReports.map(LogItem.report)
            + model.reactionTests.map(LogItem.test)
            + model.gaps.filter { $0.end.timeIntervalSince($0.start) >= 60 }.map(LogItem.gap)
        return all.filter { filter == .all || $0.kindFilter == filter }.sorted { $0.time > $1.time }
    }

    private var grouped: [(Date, [LogItem])] {
        let byDay = Dictionary(grouping: items) { Calendar.current.startOfDay(for: $0.time) }
        return byDay.keys.sorted(by: >).map { ($0, byDay[$0]!) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 560)
                Spacer()
                Menu {
                    Button("Starter …") {
                        let usual = model.usualStarters.first(where: \.isNamed)
                        editingEvent = LogEvent(time: Date(), kind: .starter, quantity: usual?.amount,
                                                name: usual?.name, amountUnit: usual?.unit)
                    }
                    ForEach(EventKind.allCases.filter { $0 != .starter }) { kind in
                        Button(kind.label + " …") {
                            editingEvent = LogEvent(time: Date(), kind: kind, quantity: kind.defaultQuantity)
                        }
                    }
                    Divider()
                    Button("Check-in …") {
                        editingReport = SelfReport(id: UUID(), time: Date(), focus: 3, note: nil)
                    }
                } label: {
                    Label("Add past entry", systemImage: "plus")
                }
                .fixedSize()
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 10)

            if items.isEmpty {
                EmptyHint(title: "No entries", systemImage: "list.bullet",
                          text: "Entries from the menu bar, the \(HotKey.displayString) shortcut, notifications and Shortcuts show up here.")
                Spacer()
            } else {
                List {
                    ForEach(grouped, id: \.0) { day, dayItems in
                        Section(day.formatted(date: .complete, time: .omitted)) {
                            ForEach(dayItems) { item in row(item) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Log")
        .sheet(item: $editingEvent) { event in
            EventEditor(event: event) { model.saveEvent($0) }
        }
        .sheet(item: $editingReport) { report in
            SelfReportEditor(report: report) { model.saveSelfReport($0) }
        }
        .confirmationDialog("Delete this entry?", isPresented: Binding(
            get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let item = confirmDelete { delete(item) }
                confirmDelete = nil
            }
        }
    }

    private func row(_ item: LogItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: item.symbol).frame(width: 20).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                if let note = item.note, !note.isEmpty {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(item.time.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary).monospacedDigit()
            switch item {
            case .event(let e):
                Button("Edit") { editingEvent = e }.buttonStyle(.borderless)
            case .report(let r):
                Button("Edit") { editingReport = r }.buttonStyle(.borderless)
            default:
                EmptyView()
            }
            if case .gap = item {} else {
                Button { confirmDelete = item } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Delete")
            }
        }
        .contextMenu {
            if case .event(let e) = item {
                Button("Edit …") { editingEvent = e }
                Button("Duplicate (now)") {
                    var copy = e
                    copy.id = UUID()
                    copy.time = Date()
                    model.saveEvent(copy)
                }
            }
            if case .gap = item {} else {
                Button("Delete", role: .destructive) { confirmDelete = item }
            }
        }
    }

    private func delete(_ item: LogItem) {
        switch item {
        case .event(let e): model.deleteEvent(e)
        case .report(let r): model.deleteSelfReport(r)
        case .test(let t): model.deleteReactionTest(t)
        case .gap: break
        }
    }
}

struct EventEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var event: LogEvent
    var onSave: (LogEvent) -> Void
    @State private var hasQuantity = true

    var body: some View {
        Form {
            Picker("Kind", selection: $event.kind) {
                ForEach(EventKind.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
            }
            DatePicker("Time", selection: $event.time)
            if event.kind == .starter {
                TextField("What", text: Binding(get: { event.name ?? "" }, set: { event.name = $0 }))
            }
            if event.kind == .custom {
                TextField("Label", text: Binding(get: { event.label ?? "" }, set: { event.label = $0 }))
            }
            if let unit = event.unit {
                HStack {
                    TextField("Amount", value: Binding(
                        get: { event.quantity ?? event.kind.defaultQuantity ?? 0 },
                        set: { event.quantity = $0 }), format: .number)
                    if event.kind == .starter {
                        Picker("Unit", selection: Binding(get: { unit }, set: { event.amountUnit = $0 })) {
                            ForEach(StarterUnit.all, id: \.self) { Text($0) }
                        }
                        .labelsHidden().fixedSize()
                    } else {
                        Text(unit)
                    }
                }
            }
            TextField("Note", text: Binding(get: { event.note ?? "" }, set: { event.note = $0.isEmpty ? nil : $0 }),
                      axis: .vertical)
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if event.unit == nil { event.quantity = nil }
                    if event.kind != .starter { event.name = nil; event.amountUnit = nil }
                    onSave(event)
                    dismiss()
                }
            }
        }
    }
}

struct SelfReportEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var report: SelfReport
    var onSave: (SelfReport) -> Void

    var body: some View {
        Form {
            DatePicker("Time", selection: $report.time)
            Stepper("Focus: \(report.focus)", value: $report.focus, in: 1...5)
            optionalStepper("Restlessness", value: $report.restlessness)
            optionalStepper("Mood", value: $report.mood)
            TextField("Note", text: Binding(get: { report.note ?? "" }, set: { report.note = $0.isEmpty ? nil : $0 }),
                      axis: .vertical)
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { onSave(report); dismiss() }
            }
        }
    }

    private func optionalStepper(_ title: String, value: Binding<Int?>) -> some View {
        HStack {
            Toggle(title, isOn: Binding(get: { value.wrappedValue != nil }, set: { value.wrappedValue = $0 ? 3 : nil }))
            if let v = value.wrappedValue {
                Stepper("\(v)", value: Binding(get: { v }, set: { value.wrappedValue = $0 }), in: 1...5)
            }
        }
    }
}
