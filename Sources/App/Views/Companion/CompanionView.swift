import SwiftUI

enum CompanionSection: String, CaseIterable, Identifiable, Hashable {
    case today, patterns, signals, experiments, log, report, sensors

    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: "Today"
        case .patterns: "Patterns"
        case .signals: "Signals"
        case .experiments: "Experiments"
        case .log: "Log"
        case .report: "Report"
        case .sensors: "Sensors & Privacy"
        }
    }
    var symbol: String {
        switch self {
        case .today: "sun.max"
        case .patterns: "chart.xyaxis.line"
        case .signals: "waveform.path.ecg.rectangle"
        case .experiments: "flask"
        case .log: "list.bullet.rectangle"
        case .report: "doc.richtext"
        case .sensors: "lock.shield"
        }
    }
    /// Deep-link path, e.g. takt://log
    static func from(path: String) -> CompanionSection? {
        switch path {
        case "today": .today
        case "patterns": .patterns
        case "signals": .signals
        case "experiments": .experiments
        case "log": .log
        case "report": .report
        case "sensors": .sensors
        default: nil
        }
    }

    var subtitle: String {
        switch self {
        case .today: "Your day at a glance"
        case .patterns: "Drift across days"
        case .signals: "One feature at a time"
        case .experiments: "Compare days"
        case .log: "Every entry"
        case .report: "PDF to keep or share"
        case .sensors: "Camera, gaps, proof"
        }
    }
}

/// Main window: understand in peace. Entry happens in the menu bar.
struct CompanionView: View {
    @Environment(AppModel.self) private var model
    @SceneStorage("companionSection") private var selectionRaw = CompanionSection.today.rawValue

    private var selection: Binding<CompanionSection?> {
        Binding(get: { CompanionSection(rawValue: selectionRaw) ?? .today },
                set: { selectionRaw = ($0 ?? .today).rawValue })
    }

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                Section {
                    ForEach([CompanionSection.today, .patterns, .signals, .experiments]) { row($0) }
                }
                Section {
                    ForEach([CompanionSection.log, .report, .sensors]) { row($0) }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .safeAreaInset(edge: .bottom) {
                Text("A tool for self-observation. No diagnosis, no advice.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .padding(10)
            }
        } detail: {
            detail
                .toolbar {
                    ToolbarItem {
                        if let lastSync = model.lastSync {
                            Text("Updated \(lastSync.formatted(date: .omitted, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    ToolbarItem {
                        Button { Task { await model.sync() } } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                }
        }
        .frame(minWidth: 860, minHeight: 600)
        .task { await model.sync() }
        .onReceive(NotificationCenter.default.publisher(for: .taktSection)) { note in
            if let path = note.object as? String, let section = CompanionSection.from(path: path) {
                selectionRaw = section.rawValue
            }
        }
        .onAppear {
            if let requested = UserDefaults.standard.string(forKey: "requestedSection") {
                selectionRaw = requested
                UserDefaults.standard.removeObject(forKey: "requestedSection")
            }
        }
    }

    private func row(_ section: CompanionSection) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(section.title)
                Text(section.subtitle).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: section.symbol)
        }
        .tag(section)
    }

    @ViewBuilder
    private var detail: some View {
        switch CompanionSection(rawValue: selectionRaw) ?? .today {
        case .today: TodayView()
        case .patterns: PatternsView()
        case .signals: SignalsView()
        case .experiments: ExperimentsView()
        case .log: LogView()
        case .report: ReportView()
        case .sensors: SensorsPrivacyView()
        }
    }
}

/// Common page frame for the sections.
struct SectionPage<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.largeTitle.bold())
                    if let subtitle { Text(subtitle).foregroundStyle(.secondary) }
                }
                content
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(title)
    }
}

/// Calm empty state.
struct EmptyHint: View {
    let title: String
    let systemImage: String
    let text: String

    var body: some View {
        ContentUnavailableView(title, systemImage: systemImage, description: Text(text))
            .frame(maxWidth: .infinity, minHeight: 220)
    }
}

extension Double {
    func fmt(_ digits: Int = 1) -> String { formatted(.number.precision(.fractionLength(digits))) }
}
