import Charts
import SwiftUI

/// Behind the Takt icon: what is running and how, a switch for every sensor, pause,
/// today's mini curve and two-second entry.
struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var flash: String?

    /// Counts tick along while the panel is open.
    private static let refreshInterval: Duration = .seconds(3)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusSection
            AttentionList()
            SensorTiles()
            if model.cameraConfig.isOn, model.cameraConfig.mode == .workBlocks { workBlockSection }
            Divider()
            if model.isQuietRun {
                QuietRunNotice(compact: true)
            } else {
                TodaySparkline(points: model.todayPoints, normalUpper: model.baseline.indexUpper,
                               starters: model.todayStarters)
                    .frame(height: 44)
            }
            Divider()
            StarterEntry(compact: true) { show($0) }
            Divider()
            FocusEntry { show($0) }
            HStack {
                WaningButton { show($0) }
                Spacer()
                EventQuickMenu { show($0) }
            }
            if let flash {
                Label(flash, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.beat)
            }
            Divider()
            actionsSection
        }
        .padding(14)
        .frame(width: 340)
        .task {
            await model.sync()
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.refreshInterval)
                await model.refreshStatus()
            }
        }
    }

    private func show(_ text: String) {
        flash = text
        Task {
            try? await Task.sleep(for: .seconds(2))
            if flash == text { flash = nil }
        }
    }

    private var statusSection: some View {
        HStack(alignment: .center, spacing: 10) {
            MenuBarIconView(icon: model.menuBarIcon, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.statusText).font(.headline)
                if let status = model.status {
                    Text("since \(status.since.formatted(date: Calendar.current.isDateInToday(status.since) ? .omitted : .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let status = model.status, status.state != .permissionMissing {
                if status.state == .paused {
                    Button("Resume") { Task { await model.setPaused(false) } }
                } else {
                    Menu("Pause") {
                        Button("30 minutes") { pause(minutes: 30) }
                        Button("1 hour") { pause(minutes: 60) }
                        Button("Until tomorrow") {
                            let tomorrow = Calendar.current.date(byAdding: .day, value: 1,
                                to: Calendar.current.startOfDay(for: Date()))!.addingTimeInterval(6 * 3600)
                            Task { await model.setPaused(true, until: tomorrow) }
                        }
                        Button("Indefinitely") { Task { await model.setPaused(true) } }
                    }
                    .fixedSize()
                }
            }
        }
    }

    private var workBlockSection: some View {
        HStack {
            if let until = model.cameraConfig.workBlockUntil, until > Date() {
                Text("Work block until \(until.formatted(date: .omitted, time: .shortened))")
                Spacer()
                Button("End block") { Task { await model.endWorkBlock() } }
            } else {
                Text("The camera waits for a work block")
                Spacer()
                Menu("Start") {
                    Button("1 hour") { Task { await model.startWorkBlock(hours: 1) } }
                    Button("2 hours") { Task { await model.startWorkBlock(hours: 2) } }
                    Button("4 hours") { Task { await model.startWorkBlock(hours: 4) } }
                }
                .fixedSize()
            }
        }
        .font(.caption)
        .controlSize(.small)
    }

    private func pause(minutes: Double) {
        Task { await model.setPaused(true, until: Date().addingTimeInterval(minutes * 60)) }
    }

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button("Open Takt…") {
                NSApp.activate()
                openWindow(id: WindowID.companion)
            }
            Button("Reaction check (1 min)…") {
                NSApp.activate()
                openWindow(id: WindowID.reactionTest)
            }
            SettingsLink { Text("Settings…") }
            Button("Check for updates…") { NSWorkspace.shared.open(Config.releasesURL) }
            Divider()
            Button("Quit Takt (sensor keeps recording)") { NSApp.terminate(nil) }
                .font(.caption)
        }
        .buttonStyle(.plain)
    }
}

/// Narrow line of today's Drift, on-beat range as a light band. No axes.
struct TodaySparkline: View {
    let points: [IndexPoint]
    let normalUpper: Double
    let starters: [Starter]

    var body: some View {
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(6 * 3600)
        let end = max(Date(), start.addingTimeInterval(12 * 3600))
        if points.isEmpty {
            Text("No windows yet today").font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Chart {
                if normalUpper.isFinite {
                    RectangleMark(xStart: .value("from", start), xEnd: .value("to", end),
                                  yStart: .value("0", 0), yEnd: .value("On beat", normalUpper))
                        .foregroundStyle(.secondary.opacity(0.12))
                }
                ForEach(points) { p in
                    LineMark(x: .value("Time", p.time), y: .value("Drift", p.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(.beat)
                }
                ForEach(starters) { i in
                    RuleMark(x: .value("Starter", i.time)).foregroundStyle(.primary.opacity(0.45))
                }
            }
            .chartXScale(domain: start...end)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .accessibilityLabel("Drift today")
        }
    }
}

/// Only what needs you, each line with its button. Empty most of the time.
struct AttentionList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = model.health.items.filter { $0.state == .attention }
        if !items.isEmpty || model.errorMessage != nil {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { HealthRow(item: $0) { model.fix($0) } }
                if let error = model.errorMessage {
                    HStack(alignment: .firstTextBaseline) {
                        Text(error).font(.caption).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("OK") { model.dismissError() }.controlSize(.small)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.drift.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// One tile per sensor, in the order of the ticks in the icon. A click switches it.
struct SensorTiles: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let live = model.status?.live
        let disabled = !model.agentReachable
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                SensorTile(title: "Keyboard", symbol: "keyboard", isOn: model.sensors.keyboard,
                           detail: live.map { "\($0.keystrokes) keys" }) { set(\.keyboard, $0) }
                SensorTile(title: "Touchpad", symbol: "cursorarrow.motionlines", isOn: model.sensors.pointer,
                           detail: live.map { $0.pointerMoves > 0 ? "\($0.clicks) clicks" : "no movement yet" }) { set(\.pointer, $0) }
            }
            GridRow {
                SensorTile(title: "App switches", symbol: "rectangle.on.rectangle", isOn: model.sensors.appSwitches,
                           detail: live.map { "\($0.appSwitches) switches" }) { set(\.appSwitches, $0) }
                SensorTile(title: "Camera", symbol: "camera", isOn: model.cameraConfig.isOn,
                           detail: cameraDetail) { on in Task { await model.setCameraEnabled(on) } }
            }
        }
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        if let live {
            Text("Counts since \(live.start.formatted(date: .omitted, time: .shortened)), when the current window began.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var cameraDetail: String {
        if let last = model.status?.lastCameraMeasurement, model.cameraStatusText == "ready" {
            return "last at \(last.time.formatted(date: .omitted, time: .shortened))"
        }
        return model.cameraStatusText
    }

    private func set(_ path: WritableKeyPath<SensorSettings, Bool>, _ on: Bool) {
        var settings = model.sensors
        settings[keyPath: path] = on
        Task { await model.setSensors(settings) }
    }
}

private struct SensorTile: View {
    let title: String
    let symbol: String
    let isOn: Bool
    let detail: String?
    let set: (Bool) -> Void

    var body: some View {
        Button { set(!isOn) } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .frame(width: 20)
                    .foregroundStyle(isOn ? Color.beat : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.callout.weight(.medium))
                    Text(isOn ? (detail ?? "on") : "off")
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: .infinity, alignment: .leading)
            .background(isOn ? AnyShapeStyle(Color.beat.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(0.5)),
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "on, \(detail ?? "")" : "off")
        .accessibilityAddTraits(.isToggle)
        .help(isOn ? "Click to switch off" : "Click to switch on")
    }
}

enum SystemSettingsLinks {
    static func openInputMonitoring() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openNotifications() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openCamera() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }
}
