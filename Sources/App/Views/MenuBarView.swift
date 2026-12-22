import Charts
import SwiftUI

/// Always there: status in one line, today's mini curve, two-second entry,
/// camera switch and pause with a duration.
struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var flash: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusSection
            if needsSetup { SetupBanner() }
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
            controlsSection
            Divider()
            actionsSection
        }
        .padding(14)
        .frame(width: 340)
        .onAppear { Task { await model.sync() } }
    }

    private func show(_ text: String) {
        flash = text
        Task {
            try? await Task.sleep(for: .seconds(2))
            if flash == text { flash = nil }
        }
    }

    private var needsSetup: Bool {
        !model.agentReachable || model.status?.inputPermission == false || !model.loginItem.isEnabled
    }

    private var statusSection: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            MenuBarGlyphView(glyph: model.menuBarGlyph)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.statusText).font(.headline)
                    if model.status?.cameraSampling == true {
                        Circle().fill(.beat).frame(width: 7, height: 7).help("Camera sampling now")
                    }
                }
                if let status = model.status {
                    Text("since \(status.since.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    private var controlsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let status = model.status, status.state != .permissionMissing {
                HStack {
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
                    Spacer()
                    // Camera is a Labs feature: only shown once switched on in Sensors & Privacy.
                    if model.labsCameraVisible || model.cameraConfig.isOn {
                        Toggle("Camera (Labs)", isOn: Binding(
                            get: { model.cameraConfig.isOn },
                            set: { on in Task { await model.setCameraEnabled(on) } }))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }
                if model.cameraConfig.isOn {
                    HStack {
                        Text("Camera: \(model.cameraStatusText)").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if model.cameraConfig.mode == .workBlocks {
                            if let until = model.cameraConfig.workBlockUntil, until > Date() {
                                Button("End block") { Task { await model.endWorkBlock() } }.controlSize(.small)
                            } else {
                                Menu("Work block") {
                                    Button("1 hour") { Task { await model.startWorkBlock(hours: 1) } }
                                    Button("2 hours") { Task { await model.startWorkBlock(hours: 2) } }
                                    Button("4 hours") { Task { await model.startWorkBlock(hours: 4) } }
                                }
                                .fixedSize().controlSize(.small)
                            }
                        }
                    }
                }
            }
        }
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

/// Shown until the agent is registered, reachable and allowed to listen.
struct SetupBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Setup incomplete", systemImage: "exclamationmark.triangle")
                .font(.subheadline.bold())
            if !model.onboardingDone {
                Text("Takt has not asked for anything yet.").font(.caption)
                Button("Open the welcome window") {
                    NotificationCenter.default.post(name: .taktOpen, object: "welcome")
                }
            } else if !model.loginItem.isEnabled {
                Text("1. Allow the sensor agent as a Login Item.").font(.caption)
                HStack {
                    Button("Register") { model.loginItem.register() }
                    if model.loginItem.needsApproval {
                        Button("Open Login Items") { model.loginItem.openSystemSettings() }
                    }
                }
            }
            if model.onboardingDone, model.status?.inputPermission == false {
                Text("2. Allow “Input Monitoring” for TaktAgent (not for Takt itself).")
                    .font(.caption)
                HStack {
                    Button("Request") { Task { await model.requestInputMonitoring() } }
                    Button("Open Settings") { SystemSettingsLinks.openInputMonitoring() }
                }
            }
            if model.loginItem.isEnabled, !model.agentReachable {
                Text("Sensor agent starting… If this stays, check Login Items.").font(.caption)
            }
        }
        .padding(8)
        .background(Color.drift.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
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
