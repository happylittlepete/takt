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
            CameraSection()
            Section("Gaps today") {
                GapList(gaps: model.todayGaps)
            }
            privacySection
            storageSection
            InboxSection().disabled(model.isDemo)
            setupSection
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
                               value: "\(m.time.formatted(date: .omitted, time: .shortened)), \(Int(m.duration / 60)) min \(Int(m.duration) % 60) s, face in \(Int(m.faceShare * 100))% of frames\(m.withEyes.map { $0 ? ", with eyes" : ", head only" } ?? "")")
            }
            if let status = model.status {
                LabeledContent("Windows waiting at the sensor agent", value: "\(status.pendingBatches)")
                if let live = status.live {
                    LabeledContent("Window being recorded",
                                   value: "since \(live.start.formatted(date: .omitted, time: .shortened)): \(live.keystrokes) keys, \(live.clicks) clicks, \(live.appSwitches) app switches")
                }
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
            Toggle("Touchpad and mouse (movement, clicks, scrolling)", isOn: sensorBinding(\.pointer))
            Toggle("Count app switches (never which app)", isOn: sensorBinding(\.appSwitches))
            if let devices = model.status?.devices {
                LabeledContent("Keyboard right now", value: label(devices.keyboard))
                LabeledContent("Pointer right now", value: label(devices.pointer))
                LabeledContent("External display", value: devices.externalDisplay ? "yes" : "no")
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
                Button("Everything as JSON …") { Task { await model.exportJSON() } }
                Button("Drift, last \(Int(AppModel.analysisLookbackDays)) days, as CSV …") { model.exportCSV() }
                Text("PDF summary: see the Report section").font(.caption).foregroundStyle(.secondary)
            }
            .disabled(model.isMovingData)
            HStack {
                Button("Import a JSON export …") { Task { await model.importJSON() } }
                    .disabled(model.isMovingData)
                if model.isMovingData { ProgressView().controlSize(.small) }
                Text(model.importMessage ?? "Adds what is missing here, for example from your other Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Delete all data …", role: .destructive) { confirmDelete = true }
                .confirmationDialog("Delete all data?", isPresented: $confirmDelete) {
                    Button("Delete everything", role: .destructive) { Task { await model.deleteAllData() } }
                } message: {
                    Text("Deletes the database, backups and whatever the sensor agent holds, including the window being recorded. This cannot be undone.")
                }
            if let error = model.errorMessage {
                Text(error).foregroundStyle(.red)
            }
        }
    }

    // MARK: Setup

    private var setupSection: some View {
        Section("Setup") {
            OpenAtLoginToggle()
            LabeledContent("Sensor agent as Login Item", value: model.loginItem.isEnabled ? "on" : "off")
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
        // The demo has no agent of its own; these buttons would change the real one.
        .disabled(model.isDemo)
    }
}

/// Also in the settings window.
struct OpenAtLoginToggle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Toggle("Open Takt at login", isOn: Binding(
            get: { model.loginItem.opensAtLogin }, set: { model.loginItem.setOpensAtLogin($0) }))
        .disabled(model.isDemo)
        if let error = model.loginItem.lastError {
            Text(error).font(.caption).foregroundStyle(.drift)
        }
    }
}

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

/// Camera: one switch, then mode, schedule, calibration and a live check. Derived
/// values only; the app never receives an image.
struct CameraSection: View {
    @Environment(AppModel.self) private var model
    @State private var preview: CameraPreview?
    @State private var previewTask: Task<Void, Never>?

    private var config: CameraConfig { model.cameraConfig }
    private var externalDisplay: Bool { model.status?.devices?.externalDisplay ?? false }
    /// The one that fits the displays connected now.
    private var calibration: GazeCalibration? { config.calibration(external: externalDisplay) }

    var body: some View {
        Section {
            Toggle("Camera (head and eyes, never an image)", isOn: Binding(
                get: { config.isOn },
                set: { on in
                    if !on { stopPreview() }
                    Task { await model.setCameraEnabled(on) }
                }))
            .disabled(!model.agentReachable)
            if config.isOn {
                stateRow
                Picker("When", selection: binding(\.mode)) {
                    Text("While you work").tag(CameraMode.sampling)
                    Text("In work blocks only").tag(CameraMode.workBlocks)
                }
                if config.mode == .workBlocks { workBlockRow }
                Picker("How often", selection: sampleBinding) {
                    Text("20 s every minute").tag(SamplePreset(sample: 20, period: 60))
                    Text("1 min every 5 min").tag(SamplePreset(sample: 60, period: 300))
                    Text("2 min every 10 min").tag(SamplePreset(sample: 120, period: 600))
                    Text("2 min every 15 min").tag(SamplePreset(sample: 120, period: 900))
                }
                Toggle("Only at set times", isOn: binding(\.schedule.enabled))
                if config.schedule.enabled { scheduleRows }
                calibrationBlock
                previewBlock
                Text(model.analysis.cameraCheck.sentence)
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Camera")
        } footer: {
            Text("Measures how often and how long you look away, how much your head moves, and blinks. Images stay in the memory of the camera service and are discarded one by one after analysis. No face recognition, and Takt never works out where on the screen you look. The green light shows every measurement. The camera pauses during video calls, with the screen locked, in Low Power Mode and below 20% battery. If somebody else sits next to you, the measurement is thrown away.")
        }
        .onDisappear {
            stopPreview()
            model.calibration.close()
        }
    }

    // MARK: State

    private var stateRow: some View {
        HStack {
            LabeledContent("Right now", value: model.cameraStatusText)
            if model.status?.cameraProblem == .notAllowed {
                Button("Open Camera settings") { SystemSettingsLinks.openCamera() }
            }
        }
    }

    private var workBlockRow: some View {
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

    @ViewBuilder
    private var scheduleRows: some View {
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

    // MARK: Calibration

    private var calibrationBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Calibration").bold()
                Spacer()
                if calibration != nil {
                    Button("Reset") {
                        var c = config
                        c.removeCalibration(external: externalDisplay)
                        apply(c)
                    }
                }
                Button(calibration == nil ? "Calibrate (15 s)" : "Calibrate again") {
                    stopPreview()
                    model.calibration.start(model: model)
                }
                .disabled(model.calibration.isRunning || model.isDemo)
            }
            Text(calibrationText).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var calibrationText: String {
        guard let c = calibration else {
            return externalDisplay
                ? "Look at five dots, so that Takt knows where your external display is. Until then the camera is paused. The calibration for the built-in display is kept."
                : "Look at five dots, so that Takt knows where your screen is. Without it, Takt assumes a laptop in front of you, and pauses with an external display."
        }
        let day = c.date.formatted(date: .abbreviated, time: .shortened)
        let setup = c.externalDisplay ? "with an external display" : "for the built-in display"
        return "Done \(day), \(setup), \(c.usesEyes ? "with head and eyes" : "with the angle of your head only")."
    }

    // MARK: Live check

    private var previewBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Live check").bold()
                Spacer()
                Button(previewTask != nil ? "Stop" : "Start") {
                    previewTask != nil ? stopPreview() : startPreview()
                }
                .disabled(model.isDemo)
            }
            Text("Look around and see what Takt makes of it. Values only, never the camera image.")
                .font(.caption).foregroundStyle(.secondary)
            if let p = preview {
                Grid(alignment: .leading, horizontalSpacing: 18) {
                    if let why = p.pauseReason?.label ?? p.problem?.label {
                        GridRow { Text("Measurement"); Text("none: \(why)") }
                    } else {
                        GridRow { Text("Face"); Text(p.faceFound ? "found" : "not found") }
                        if p.faceFound {
                            GridRow { Text("Eyes"); Text(p.eyesFound ? "readable" : "not readable, using the head alone") }
                            if let direction = p.direction { GridRow { Text("Looking"); Text(direction.label) } }
                            if let yaw = p.yawDeg, let pitch = p.pitchDeg {
                                GridRow { Text("Head"); Text("side \(yaw.fmt(0))°, tilt \(pitch.fmt(0))°").monospacedDigit() }
                            }
                        }
                    }
                }
                .font(.callout)
            } else if previewTask != nil {
                ProgressView().controlSize(.small)
            }
        }
    }

    /// A forgotten live check must not keep the camera on.
    private static let previewLimit: TimeInterval = 120

    private func startPreview() {
        preview = nil
        previewTask = Task {
            let end = Date().addingTimeInterval(Self.previewLimit)
            while !Task.isCancelled, Date() < end {
                let next = await model.cameraPreview(seconds: 0.5)
                guard !Task.isCancelled else { return }
                preview = next
                try? await Task.sleep(for: .milliseconds(preview?.faceFound == true ? 50 : 600))
            }
            stopPreview()
        }
    }

    private func stopPreview() {
        previewTask?.cancel()
        previewTask = nil
        preview = nil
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
