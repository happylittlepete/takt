import SwiftUI

/// What is measured right now, and a switch for everything. Trust through visibility.
struct SensorsPrivacyView: View {
    @Environment(AppModel.self) private var model
    @State private var entitlements: [EntitlementInspector.Report] = []
    @State private var confirmDelete = false

    var body: some View {
        Form {
            statusSection
            sensorSection
            Section("Gaps today") {
                GapList(gaps: model.todayGaps)
            }
            privacySection
            storageSection
            InboxSection()
            setupSection
            LabsSection()
        }
        .formStyle(.grouped)
        .navigationTitle("Sensors & Privacy")
        .task {
            await model.refreshStatus()
            entitlements = EntitlementInspector.inspectAll()
        }
    }

    // MARK: Status

    private var statusSection: some View {
        Section("Status") {
            LabeledContent("Capture", value: model.statusText)
            LabeledContent("Camera", value: model.cameraStatusText)
            if let m = model.status?.lastCameraMeasurement {
                LabeledContent("Last camera measurement",
                               value: "\(m.time.formatted(date: .omitted, time: .shortened)), \(Int(m.duration / 60)) min \(Int(m.duration) % 60) s, face in \(Int(m.faceShare * 100))% of frames")
            }
            if let status = model.status {
                LabeledContent("Windows waiting at the sensor agent", value: "\(status.pendingBatches)")
                if status.droppedEvents > 0 {
                    LabeledContent("Dropped events (buffer full)", value: "\(status.droppedEvents)")
                }
            }
        }
    }

    // MARK: Sensors

    private var sensorSection: some View {
        Section {
            Toggle("Keyboard (timing and category, never keys)", isOn: sensorBinding(\.keyboard))
            Toggle("Pointer (movement, clicks, scrolling)", isOn: sensorBinding(\.pointer))
            Toggle("Count app switches (never which app)", isOn: sensorBinding(\.appSwitches))
            if let devices = model.status?.devices {
                LabeledContent("Keyboard right now", value: label(devices.keyboard))
                LabeledContent("Pointer right now", value: label(devices.pointer))
                LabeledContent("External display", value: devices.externalDisplay ? "yes (camera paused)" : "no")
                if !devices.perEventAttribution {
                    Text("In sandbox mode, devices cannot be told apart. Values count as “unknown”.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Sensors")
        } footer: {
            Text("Sensors that are off are discarded already inside the sensor agent.")
        }
    }

    private func sensorBinding(_ path: WritableKeyPath<SensorSettings, Bool>) -> Binding<Bool> {
        Binding(get: { model.sensors[keyPath: path] },
                set: { value in
                    var s = model.sensors
                    s[keyPath: path] = value
                    Task { await model.setSensors(s) }
                })
    }

    private func label(_ d: DeviceClass) -> String {
        switch d {
        case .builtIn: "built-in"
        case .external: "external"
        case .unknown: "unknown"
        }
    }

    // MARK: Privacy proof

    private var privacySection: some View {
        Section {
            Text("No part of Takt can reach the network.").font(.headline)
            ForEach(entitlements) { report in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(report.name).bold()
                        Spacer()
                        badge(report.hasNetwork ? "Network!" : "no network", ok: !report.hasNetwork)
                        badge(report.sandboxed ? "Sandbox" : "no sandbox", ok: report.sandboxed)
                        if report.camera { badge("Camera", ok: true) }
                    }
                    if report.signed {
                        Text(report.entitlements.keys.sorted().map { key in
                            "\(key.replacingOccurrences(of: "com.apple.security.", with: "")): \(report.entitlements[key] ?? "")"
                        }.joined(separator: "\n"))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    } else {
                        Text("Signature unreadable (\(report.path))").font(.caption).foregroundStyle(.drift)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Privacy proof")
        } footer: {
            Text("Read from the code signatures of the three programs. Checked at build time: scripts/verify-isolation.sh")
        }
    }

    private func badge(_ text: String, ok: Bool) -> some View {
        Text(text).font(.caption2.bold())
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background((ok ? Color.beat : Color.red).opacity(0.15), in: Capsule())
    }

    // MARK: Storage

    private var storageSection: some View {
        @Bindable var model = model
        return Section("Stored") {
            if let s = model.storage {
                LabeledContent("Windows", value: "\(s.windows)")
                LabeledContent("Entries", value: "\(s.entries)")
                LabeledContent("Storage size", value: ByteCountFormatter.string(fromByteCount: s.bytes, countStyle: .file))
                LabeledContent("Oldest entry", value: s.oldest?.formatted(date: .abbreviated, time: .omitted) ?? "–")
            }
            Picker("Retention", selection: $model.retentionDays) {
                Text("Keep forever").tag(0)
                Text("30 days").tag(30)
                Text("90 days").tag(90)
                Text("180 days").tag(180)
                Text("365 days").tag(365)
            }
            Text("Older raw data is deleted automatically overnight.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Everything as JSON …") { model.exportJSON() }
                Button("Drift, last \(Int(AppModel.analysisLookbackDays)) days, as CSV …") { model.exportCSV() }
                Text("PDF summary: see the Report section").font(.caption).foregroundStyle(.secondary)
            }
            Button("Delete all data …", role: .destructive) { confirmDelete = true }
                .confirmationDialog("Delete all data?", isPresented: $confirmDelete) {
                    Button("Delete everything", role: .destructive) { Task { await model.deleteAllData() } }
                } message: {
                    Text("Deletes the database, backups and any windows the sensor agent has not handed over yet. This cannot be undone.")
                }
            if let error = model.errorMessage {
                Text(error).foregroundStyle(.red)
            }
        }
    }

    // MARK: Setup

    private var setupSection: some View {
        Section("Setup") {
            LabeledContent("Login Item", value: model.loginItem.isEnabled ? "on" : "off")
            HStack {
                if model.loginItem.isEnabled {
                    Button("Unregister sensor agent") { Task { await model.loginItem.unregister() } }
                } else {
                    Button("Allow in Login Items") { model.loginItem.register() }
                }
                Button("Open Login Items settings") { model.loginItem.openSystemSettings() }
            }
            HStack {
                Button("Request Input Monitoring") { Task { await model.requestInputMonitoring() } }
                Button("Open Input Monitoring settings") { SystemSettingsLinks.openInputMonitoring() }
                Button("Open Camera settings") { SystemSettingsLinks.openCamera() }
            }
            Text("Only “TaktAgent” needs Input Monitoring and Camera. The companion app must not appear there.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Camera: mode, schedule, last measurement, setup preview (derived values only).
/// One user-chosen text file that iPhone Shortcuts append to (docs/shortcuts.md).
struct InboxSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            if let name = model.inboxFileName {
                LabeledContent("File", value: name)
                if let last = model.inboxLastImport {
                    LabeledContent("Last import",
                                   value: "\(last.count) entries, \(last.date.formatted(date: .omitted, time: .shortened))")
                }
                HStack {
                    Button("Read now") { model.importInbox() }
                    Button("Choose another file …") { model.chooseInboxFile() }
                    Spacer()
                    Button("Stop reading", role: .destructive) { model.forgetInboxFile() }
                }
            } else {
                Button("Choose inbox file …") { model.chooseInboxFile() }
            }
        } header: {
            Text("Inbox from your phone")
        } footer: {
            Text("Takt reads one file you choose, read-only, every 15 minutes. If it lies in iCloud Drive, iCloud syncs it, by your choice; Takt itself still cannot reach the network. Lines older than 14 days are ignored.")
        }
    }
}

/// The camera is a Labs feature: highest trust and energy cost, and it never
/// measures on a docked laptop. Offered mainly when typing alone is unclear.
struct LabsSection: View {
    @Environment(AppModel.self) private var model

    private var advice: String {
        switch model.analysis.tracking.verdict {
        case .tracks:
            "Typing already tracks you. The camera is not needed."
        case .doesNotTrack:
            "Typing does not track you. The camera is unlikely to change that, but you can try."
        case .unclear:
            "Takt cannot yet tell whether typing tracks you. Head angle and looking away may add a signal."
        }
    }

    var body: some View {
        @Bindable var model = model
        Section {
            Toggle("Camera experiments", isOn: $model.labsCameraVisible)
            Text(advice).font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("Labs")
        } footer: {
            Text("Labs features are experimental and off by default. The camera uses the built-in camera only and pauses with an external display.")
        }
        if model.labsCameraVisible || model.cameraConfig.isOn {
            CameraSection()
        }
    }
}

struct CameraSection: View {
    @Environment(AppModel.self) private var model
    @State private var preview: CameraPreview?
    @State private var previewRunning = false
    @State private var previewTask: Task<Void, Never>?

    private var config: CameraConfig { model.cameraConfig }

    var body: some View {
        Section {
            Picker("Mode", selection: binding(\.mode)) {
                ForEach(CameraMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if config.mode != .off {
                Picker("Sampling", selection: sampleBinding) {
                    Text("1 min every 5 min").tag(SamplePreset(sample: 60, period: 300))
                    Text("2 min every 10 min").tag(SamplePreset(sample: 120, period: 600))
                    Text("2 min every 15 min").tag(SamplePreset(sample: 120, period: 900))
                    Text("20 s every minute").tag(SamplePreset(sample: 20, period: 60))
                }
                if config.mode == .workBlocks {
                    HStack {
                        if let until = config.workBlockUntil, until > Date() {
                            Text("Work block until \(until.formatted(date: .omitted, time: .shortened))")
                            Spacer()
                            Button("End") { Task { await model.endWorkBlock() } }
                        } else {
                            Text("No work block active")
                            Spacer()
                            Button("Start 1 h") { Task { await model.startWorkBlock(hours: 1) } }
                            Button("Start 2 h") { Task { await model.startWorkBlock(hours: 2) } }
                        }
                    }
                }
                Toggle("Schedule", isOn: binding(\.schedule.enabled))
                if config.schedule.enabled {
                    HStack {
                        ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                            Toggle(Calendar.current.veryShortWeekdaySymbols[day - 1], isOn: Binding(
                                get: { config.schedule.weekdays.contains(day) },
                                set: { on in
                                    var c = config
                                    if on { c.schedule.weekdays.insert(day) } else { c.schedule.weekdays.remove(day) }
                                    apply(c)
                                }))
                            .toggleStyle(.button)
                        }
                    }
                    Stepper("From \(config.schedule.startHour):00", value: binding(\.schedule.startHour), in: 0...23)
                    Stepper("Until \(config.schedule.endHour):00", value: binding(\.schedule.endHour), in: 1...24)
                }
                LabeledContent("State", value: model.cameraStatusText)
            }
            previewBlock
        } header: {
            Text("Camera (Labs)")
        } footer: {
            Text("Images stay in the camera service’s memory and are discarded after analysis. Only geometry (head angle, eye opening, face size), no face recognition. The green camera light shows every measurement. Pauses automatically during video calls, with an external display, when the screen is locked, in Low Power Mode and below 20% battery.")
        }
        .onDisappear { stopPreview() }
    }

    private var previewBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Setup preview").bold()
                Spacer()
                Button(previewRunning ? "Stop preview" : "Start preview") {
                    previewRunning ? stopPreview() : startPreview()
                }
            }
            Text("Shows only the derived values live, never the camera image.").font(.caption).foregroundStyle(.secondary)
            if let p = preview {
                Grid(alignment: .leading, horizontalSpacing: 18) {
                    GridRow { Text("Face"); Text(p.faceFound ? "found" : "not found") }
                    GridRow { Text("On screen"); Text(p.onScreen ? "yes" : "no") }
                    if let yaw = p.relativeYawDeg, let pitch = p.relativePitchDeg {
                        GridRow { Text("Head relative to center"); Text("side \(yaw.fmt(0))°, tilt \(pitch.fmt(0))°").monospacedDigit() }
                    }
                    if let size = p.faceSize {
                        GridRow { Text("Face size"); Text("\(Int(size * 100))% of image width") }
                    }
                }
                .font(.callout)
                Button("Save current sitting position as center") {
                    var c = config
                    c.centerYawDeg = p.yawDeg
                    c.centerPitchDeg = p.pitchDeg
                    apply(c)
                }
                .disabled(!p.faceFound || p.yawDeg == nil)
            } else if previewRunning {
                ProgressView().controlSize(.small)
            }
            if config.centerYawDeg != nil {
                HStack {
                    Text("Saved center: side \((config.centerYawDeg ?? 0).fmt(0))°, tilt \((config.centerPitchDeg ?? 0).fmt(0))°")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Reset") {
                        var c = config
                        c.centerYawDeg = nil
                        c.centerPitchDeg = nil
                        apply(c)
                    }
                    .buttonStyle(.link).font(.caption)
                }
            }
        }
    }

    private func startPreview() {
        previewRunning = true
        previewTask = Task {
            while !Task.isCancelled {
                if let p = await model.cameraPreview() { preview = p }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    private func stopPreview() {
        previewTask?.cancel()
        previewTask = nil
        previewRunning = false
    }

    private struct SamplePreset: Hashable {
        var sample: Double
        var period: Double
    }

    private var sampleBinding: Binding<SamplePreset> {
        Binding(get: { SamplePreset(sample: config.sampleSeconds, period: config.periodSeconds) },
                set: { preset in
                    var c = config
                    c.sampleSeconds = preset.sample
                    c.periodSeconds = preset.period
                    apply(c)
                })
    }

    private func binding<T>(_ path: WritableKeyPath<CameraConfig, T>) -> Binding<T> {
        Binding(get: { config[keyPath: path] },
                set: { value in
                    var c = config
                    c[keyPath: path] = value
                    apply(c)
                })
    }

    private func apply(_ config: CameraConfig) {
        Task { await model.setCameraConfig(config) }
    }
}
