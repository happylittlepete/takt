import AppKit
import CryptoKit
import Observation
import UniformTypeIdentifiers

/// Everything derived from the database in one background pass.
struct AnalysisSnapshot: Sendable {
    var points: [IndexPoint]
    var rows: [FeatureRow]
    var days: [DayRecord]
    var signals: [SignalSeries]
    var effect: EffectWindowEstimate
    var tracking: TrackingCheck
    var cameraCheck: CameraCheck
    var curve: DailyCurve
    var context: [ContextWindow]
    var camera: [CameraWindow]
    var computedAt: Date

    static let empty = AnalysisSnapshot(
        points: [], rows: [], days: [], signals: [],
        effect: EffectWindowEstimate(onset: nil, end: nil, days: 0),
        tracking: TrackingCheck(verdict: .unclear, correlation: nil, pairs: 0, days: 0,
                                checkInsNeeded: TrackingVerdict.minimumPairs, daysNeeded: TrackingVerdict.minimumDays),
        cameraCheck: .collecting,
        curve: .empty, context: [], camera: [], computedAt: .distantPast)
}

struct StorageStats: Sendable {
    var windows: Int
    var entries: Int
    var bytes: Int64
    var oldest: Date?
    /// Start of the newest window, for the health check.
    var newestWindow: Date?
}

/// Central state of the main app. No system rights: it only talks to the agent
/// over XPC and to its own encrypted database.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let agent = AgentClient()
    let loginItem = LoginItemManager()
    let calibration = CalibrationController()
    /// `Takt --demo`: a simulated month in a throwaway database. No agent, no
    /// reminders, nothing written to the real database. Used for screenshots.
    let isDemo = CommandLine.arguments.contains("--demo")

    private(set) var database: Database?
    private(set) var status: AgentStatus?
    private(set) var agentReachable = false
    private(set) var lastSync: Date?
    private(set) var errorMessage: String?
    /// Result of the last import, for display.
    private(set) var importMessage: String?
    /// Export or import running.
    private(set) var isMovingData = false
    /// Windows still at the agent right after a sync (0 = all saved).
    private(set) var unsavedWindows = 0
    /// nil until asked once; asking never shows a prompt.
    private(set) var notificationsAllowed: Bool?
    private(set) var healthCheckedAt: Date?
    private(set) var isCheckingHealth = false

    private(set) var baseline = Baseline.empty
    private(set) var analysis = AnalysisSnapshot.empty
    private(set) var events: [LogEvent] = []
    private(set) var selfReports: [SelfReport] = []
    private(set) var reactionTests: [ReactionTestResult] = []
    private(set) var gaps: [Gap] = []
    private(set) var storage: StorageStats?
    /// Bumped after every entry change so views can refresh.
    private(set) var revision = 0

    // MARK: Settings (UserDefaults)

    var reminderHours: [Int] { didSet { save(reminderHours, "reminderHours"); configureReminders() } }
    var morningEnabled: Bool { didSet { save(morningEnabled, "morningEnabled"); configureReminders() } }
    var morningHour: Int { didSet { save(morningHour, "morningHour"); configureReminders() } }
    var morningMinute: Int { didSet { save(morningMinute, "morningMinute"); configureReminders() } }
    var noonCheckEnabled: Bool { didSet { save(noonCheckEnabled, "noonCheckEnabled") } }
    var noonHour: Int { didSet { save(noonHour, "noonHour") } }
    /// What usually starts the day, logged together with one click.
    var usualStarters: [StarterPreset] {
        get { privateSettings.usualStarters }
        set { privateSettings.usualStarters = newValue; savePrivateSettings() }
    }
    /// Printed on page 1 of the report.
    var reportQuestions: String {
        get { privateSettings.reportQuestions }
        set { privateSettings.reportQuestions = newValue; savePrivateSettings() }
    }
    /// Kept in the encrypted database, unlike the settings below.
    private var privateSettings = PrivateSettings()
    /// 0 = keep everything.
    var retentionDays: Int { didSet { save(retentionDays, "retentionDays") } }
    var hotKeyEnabled: Bool { didSet { save(hotKeyEnabled, "hotKeyEnabled"); HotKey.shared.setEnabled(hotKeyEnabled) } }
    /// Set when the welcome window is finished. Until then Takt asks for nothing.
    var onboardingDone: Bool { didSet { save(onboardingDone, "onboardingDone") } }
    /// Start of the quiet run: curves stay hidden for `quietRunDays` (or until the
    /// tracking check has a verdict), so watching the curve cannot shape the data.
    var quietRunStart: Date? { didSet { save(quietRunStart, "quietRunStart") } }
    /// The user chose to see curves during the quiet run.
    var revealCurves: Bool { didSet { save(revealCurves, "revealCurves") } }
    var weeklyReviewEnabled: Bool { didSet { save(weeklyReviewEnabled, "weeklyReviewEnabled") } }
    /// Offer a 1-minute reaction check right after a starter and after "Feeling it fade".
    var offerReactionChecks: Bool { didSet { save(offerReactionChecks, "offerReactionChecks") } }
    /// A notification when the camera cannot follow you, or nothing is measured at all.
    var warningsEnabled: Bool { didSet { save(warningsEnabled, "warningsEnabled") } }
    /// The second menu bar icon, with the health check behind it.
    var showSquirrel: Bool { didSet { save(showSquirrel, "showSquirrel") } }

    nonisolated static let analysisLookbackDays = 60.0
    static let quietRunDays = 28
    /// No second reaction-check offer within this time.
    static let checkOfferSpacing: TimeInterval = 2 * 3600
    static let syncInterval: TimeInterval = 15 * 60
    static let checkInterval: TimeInterval = 5 * 60
    /// With nothing new, results are recomputed at most this often (the lookback moves on).
    static let analysisMaxAge: TimeInterval = 3600

    /// The system runs the nightly jobs when it suits; a Mac that is off or on battery every
    /// night may never get to them. After this long, Takt runs them itself.
    static let nightlyOverdue: TimeInterval = 36 * 3600

    private var syncTimer: Timer?
    private var checkTimer: Timer?
    private var nightly: NSBackgroundActivityScheduler?

    private init() {
        let d = UserDefaults.standard
        reminderHours = d.array(forKey: "reminderHours") as? [Int] ?? [10, 13, 16, 19]
        morningEnabled = d.object(forKey: "morningEnabled") as? Bool ?? true
        morningHour = d.object(forKey: "morningHour") as? Int ?? 8
        morningMinute = d.object(forKey: "morningMinute") as? Int ?? 0
        noonCheckEnabled = d.object(forKey: "noonCheckEnabled") as? Bool ?? true
        noonHour = d.object(forKey: "noonHour") as? Int ?? 12
        retentionDays = d.object(forKey: "retentionDays") as? Int ?? 0
        hotKeyEnabled = d.object(forKey: "hotKeyEnabled") as? Bool ?? true
        onboardingDone = d.bool(forKey: "onboardingDone")
        quietRunStart = d.object(forKey: "quietRunStart") as? Date
        revealCurves = d.bool(forKey: "revealCurves")
        weeklyReviewEnabled = d.object(forKey: "weeklyReviewEnabled") as? Bool ?? true
        offerReactionChecks = d.object(forKey: "offerReactionChecks") as? Bool ?? true
        warningsEnabled = d.object(forKey: "warningsEnabled") as? Bool ?? true
        warnings = d.data(forKey: "healthWarnings")
            .flatMap { try? JSONDecoder().decode(HealthWarnings.self, from: $0) } ?? HealthWarnings()
        showSquirrel = d.object(forKey: "showSquirrel") as? Bool ?? true
    }

    /// The demo shares the settings file with the real app, so it must not write to it.
    private func save(_ value: Any?, _ key: String) {
        guard !isDemo else { return }
        UserDefaults.standard.set(value, forKey: key)
    }

    private func savePrivateSettings() {
        saving { try privateSettings.save(to: $0) }
    }

    // MARK: Lifecycle

    func start() {
        if isDemo {
            openDemoDatabase()
            status = Self.demoStatus
            agentReachable = true
            Task { await sync() }
            return
        }
        openDatabase()
        loginItem.refresh()
        // Before the welcome window is done, Takt registers and asks for nothing.
        // It also leaves the agent alone if you unregistered it.
        if onboardingDone, !loginItem.isSwitchedOff,
           loginItem.status == .notRegistered || loginItem.status == .notFound {
            loginItem.register()
        }
        agent.onStatus = { [weak self] status in self?.apply(status) }
        agent.onInterruption = { [weak self] in
            self?.agentReachable = false
            Task {
                // launchd needs a moment; the call starts the agent again.
                try? await Task.sleep(for: .seconds(2))
                await self?.refreshStatus()
            }
        }

        syncTimer = repeating(Self.syncInterval, tolerance: 5 * 60) { await AppModel.shared.sync() }
        checkTimer = repeating(Self.checkInterval, tolerance: 60) { await AppModel.shared.periodicChecks() }

        HotKey.shared.onPress = { QuickEntryPanel.shared.show() }
        HotKey.shared.setEnabled(hotKeyEnabled)

        scheduleNightlyJobs()
        configureReminders()
        Task { await sync() }
        if !onboardingDone {
            // The menu bar label (which opens windows) needs a moment to exist.
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                NotificationCenter.default.post(name: .taktOpen, object: "welcome")
            }
        }
    }

    /// Last step of the welcome window.
    func finishOnboarding(openAtLogin: Bool) {
        onboardingDone = true
        if openAtLogin != loginItem.opensAtLogin { loginItem.setOpensAtLogin(openAtLogin) }
        if quietRunStart == nil { quietRunStart = Date() }
        configureReminders()
        Task { await sync() }
    }

    private func repeating(_ interval: TimeInterval, tolerance: TimeInterval,
                           _ body: @escaping @MainActor () async -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in Task { @MainActor in await body() } }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func configureReminders() {
        // The notification permission prompt belongs to the welcome window, not to launch.
        guard onboardingDone, !isDemo else { return }
        let settings = Reminders.Settings(
            focusHours: reminderHours, morningEnabled: morningEnabled,
            morningHour: morningHour, morningMinute: morningMinute,
            noonEnabled: noonCheckEnabled, noonHour: noonHour)
        Task { await Reminders.configure(settings) }
    }

    private func openDatabase() {
        do {
            let sealer = Sealer(key: try KeyVault.symmetricKey(account: "app-database"))
            let opened = try Database(directory: try Database.defaultDirectory(), sealer: sealer)
            database = opened
            if let recovery = opened.recovery { errorMessage = Self.message(for: recovery) }
            privateSettings = try PrivateSettings.load(from: opened, movingFrom: .standard)
            if let stored = try opened.fetch(Baseline.self, from: .baseline, since: .distantPast).last {
                baseline = stored
            }
        } catch {
            errorMessage = "Could not open the database: \(error.localizedDescription)"
        }
    }

    private static func message(for recovery: Database.Recovery) -> String {
        switch recovery {
        case .restoredBackup(let day):
            "The database was damaged. Takt restored the backup of \(day); what came later is missing. The damaged file is kept."
        case .startedEmpty:
            "The database was damaged and no backup could be used, so Takt started an empty one. The damaged file is kept."
        case .keyMissing:
            "The database was encrypted on another Mac, and its key does not move along. Takt started an empty one and kept the old file. To move your data, export it as JSON on the other Mac and import it here."
        }
    }

    /// Fills a temporary database from the simulator, up to now.
    private func openDemoDatabase() {
        do {
            let directory = FileManager.default.temporaryDirectory
                .appending(path: "takt-demo-\(UUID().uuidString)", directoryHint: .isDirectory)
            let db = try Database(directory: directory, sealer: Sealer(key: SymmetricKey(size: .bits256)))
            // `--full-day` also fills the rest of today, for screenshots.
            let now = CommandLine.arguments.contains("--full-day")
                ? Calendar.current.startOfDay(for: Date()).addingTimeInterval(86_399) : Date()
            var person = SimulatedPerson()
            person.end = now
            person.steadyEndJitterHours = 0.8
            let data = Simulator.dataset(person)
            func done(_ start: Date, _ duration: TimeInterval) -> Bool { start.addingTimeInterval(duration) <= now }
            try db.store(WindowBatch(
                id: UUID(), created: now,
                keyboard: data.keyboard.filter { done($0.start, $0.duration) },
                pointer: data.pointer.filter { done($0.start, $0.duration) },
                camera: data.camera.filter { done($0.start, $0.duration) },
                gaps: data.gaps.filter { $0.end <= now },
                activity: data.context.filter { done($0.start, $0.duration) }))
            for e in data.events where e.time <= now { try db.insert(e, id: e.id, time: e.time, into: .event) }
            for r in data.selfReports where r.time <= now { try db.insert(r, id: r.id, time: r.time, into: .selfReport) }
            for t in data.reactionTests where t.time <= now {
                try db.insert(t, id: t.id, time: t.time, into: .reactionTest)
            }
            database = db
            usualStarters = Simulator.laterRoutine
        } catch {
            errorMessage = "Could not create the demo data: \(error.localizedDescription)"
        }
    }

    // MARK: Agent sync and control

    private var syncTask: Task<Void, Never>?
    /// Set while everything is being deleted: a sync in between would store windows again.
    private var isDeleting = false

    /// Pull finished windows from the agent, store them, then acknowledge. Calls that
    /// arrive while one is running (timer, menu, window) wait for that one.
    func sync() async {
        if let running = syncTask { return await running.value }
        guard !isDeleting else { return }
        let task = Task { await performSync() }
        syncTask = task
        await task.value
        syncTask = nil
    }

    private func performSync() async {
        guard !isDemo else { return refreshResults(changed: false) }
        importInbox()
        loginItem.refresh()
        guard let status = await agent.status() else {
            agentReachable = false
            self.status = nil
            return refreshResults(changed: false)
        }
        apply(status)
        await restartOutdatedAgent()
        guard let database, await finishDiscarding() else { return refreshResults(changed: false) }

        var changed = false
        // Page by page. Stops when a page is empty or saving fails, so it cannot run on.
        while true {
            let batches = await agent.pendingBatches()
            var stored: [UUID] = []
            for batch in batches {
                do {
                    try database.store(batch)
                    stored.append(batch.id)
                } catch {
                    errorMessage = "Saving failed: \(error.localizedDescription)"
                    break
                }
            }
            guard !stored.isEmpty else { break }
            changed = true
            await agent.acknowledge(stored)
            if stored.count < batches.count { break }
        }
        lastSync = Date()
        await refreshStatus()
        unsavedWindows = self.status?.pendingBatches ?? 0
        refreshResults(changed: changed)
    }

    /// "Delete all data" while the agent did not answer: its windows go before anything is
    /// fetched. False = still not done, so fetch nothing.
    private func finishDiscarding() async -> Bool {
        guard agentDiscardDue else { return true }
        guard await agent.discardPendingData() else { return false }
        agentDiscardDue = false
        return true
    }

    private var agentDiscardDue: Bool {
        get { UserDefaults.standard.bool(forKey: "agentDiscardDue") }
        set { save(newValue, "agentDiscardDue") }
    }

    /// Opening the menu must not decrypt two months of windows again for nothing.
    private func refreshResults(changed: Bool) {
        let age = Date().timeIntervalSince(analysis.computedAt)
        guard changed || age > Self.analysisMaxAge || !Calendar.current.isDateInToday(analysis.computedAt) else { return }
        reloadEntries()
        recomputeAnalysis()
    }

    private var agentRestarted = false

    /// After an update, once per launch.
    private func restartOutdatedAgent() async {
        guard !agentRestarted, loginItem.isEnabled, let status,
              (status.protocolVersion ?? 1) != Config.agentProtocolVersion else { return }
        await restartAgent()
    }

    func restartAgent() async {
        agentRestarted = true
        await loginItem.restart()
        await refreshStatus()
    }

    private func apply(_ status: AgentStatus) {
        self.status = status
        agentReachable = true
    }

    // MARK: Health check

    var health: HealthCheck {
        if isDemo {
            return HealthCheck(items: [.init(title: "Demo", state: .ok, detail: "A simulated month, no sensor agent.")])
        }
        return HealthCheck.evaluate(.init(
            onboardingDone: onboardingDone, agentRegistered: loginItem.isEnabled,
            agentSwitchedOff: loginItem.isSwitchedOff, agentReachable: agentReachable,
            status: status, databaseOpen: database != nil, unsavedWindows: unsavedWindows,
            lastWindow: storage?.newestWindow, notificationsAllowed: notificationsAllowed))
    }

    private var warnings: HealthWarnings

    /// One notification per cause and day, and only once it has lasted.
    private func warnIfNeeded() async {
        guard warningsEnabled, onboardingDone, !isDemo, notificationsAllowed == true else { return }
        let (post, withdraw) = warnings.update(health.items, now: Date())
        Reminders.withdrawWarnings(withdraw)
        if let data = try? JSONEncoder().encode(warnings) { save(data, "healthWarnings") }
        for item in post {
            guard let alert = item.alert else { continue }
            await Reminders.postWarning(id: alert.id, title: alert.title, body: item.detail)
        }
    }

    /// Runs when the squirrel is clicked: ask the agent, fetch and save what is waiting.
    func checkHealth() async {
        guard !isCheckingHealth else { return }
        isCheckingHealth = true
        defer { isCheckingHealth = false }
        if !isDemo {
            loginItem.refresh()
            notificationsAllowed = await Reminders.allowed()
        }
        await sync()
        healthCheckedAt = Date()
    }

    /// The button next to a health line.
    func fix(_ fix: HealthCheck.Fix) {
        switch fix {
        case .openWelcome: NotificationCenter.default.post(name: .taktOpen, object: "welcome")
        case .registerAgent:
            loginItem.register()
            if loginItem.needsApproval { loginItem.openSystemSettings() }
        case .openLoginItems: loginItem.openSystemSettings()
        case .requestInputMonitoring: Task { await requestInputMonitoring() }
        case .resume: Task { await setPaused(false) }
        case .openSensors: NotificationCenter.default.post(name: .taktOpen, object: "sensors")
        case .openNotifications: SystemSettingsLinks.openNotifications()
        case .restartAgent: Task { await restartAgent() }
        case .openCamera: SystemSettingsLinks.openCamera()
        case .calibrate: calibration.start(model: self)
        }
    }

    func dismissError() { errorMessage = nil }

    func refreshStatus() async {
        guard !isDemo else { return }
        let answer = await agent.status()
        status = answer
        agentReachable = answer != nil
    }

    /// Runs one command and shows its effect. In demo mode only the shown status changes.
    private func command(_ demo: (inout AgentStatus) -> Void, _ send: () async -> Void) async {
        if isDemo {
            if var simulated = status { demo(&simulated); status = simulated }
            return
        }
        await send()
        await refreshStatus()
    }

    func setPaused(_ paused: Bool, until: Date? = nil) async {
        await command({
            $0.state = paused ? .paused : .recording
            $0.pausedUntil = until
            $0.since = Date()
            $0.live = paused ? nil : Self.demoStatus.live
        }) { await agent.setPause(paused, until: until) }
    }

    /// The one camera switch. Off takes effect at once, in the middle of a measurement too.
    func setCameraEnabled(_ enabled: Bool) async {
        await command({
            var config = $0.camera ?? .default
            config.mode = enabled ? .sampling : .off
            $0.camera = config
            $0.cameraPauseReason = enabled ? nil : .off
        }) { await agent.setCameraEnabled(enabled) }
    }

    var cameraConfig: CameraConfig { status?.camera ?? .default }

    func setCameraConfig(_ config: CameraConfig) async {
        await command({
            $0.camera = config
            $0.cameraPauseReason = config.isOn ? nil : .off
        }) { await agent.setCameraConfig(config) }
    }

    func startWorkBlock(hours: Double) async {
        var config = cameraConfig
        config.workBlockUntil = Date().addingTimeInterval(hours * 3600)
        await setCameraConfig(config)
    }

    func endWorkBlock() async {
        var config = cameraConfig
        config.workBlockUntil = nil
        await setCameraConfig(config)
    }

    var sensors: SensorSettings { status?.sensors ?? .all }

    func setSensors(_ settings: SensorSettings) async {
        await command({ $0.sensors = settings }) { await agent.setSensors(settings) }
    }

    func cameraPreview(seconds: Double) async -> CameraPreview? {
        isDemo ? nil : await agent.cameraPreview(seconds: seconds)
    }

    private static var demoStatus: AgentStatus {
        AgentStatus(
            state: .recording, since: Date().addingTimeInterval(-2.4 * 3600), pendingBatches: 0,
            inputPermission: true, cameraEnabled: true, cameraSampling: false, droppedEvents: 0,
            camera: CameraConfig(mode: .sampling, sampleSeconds: 120, periodSeconds: 600, schedule: .workdays),
            lastCameraMeasurement: CameraMeasurement(time: Date().addingTimeInterval(-240), duration: 120, faceShare: 0.97,
                                                     withEyes: true),
            sensors: .all,
            devices: DeviceInfo(keyboard: .builtIn, pointer: .builtIn, externalDisplay: false, perEventAttribution: true),
            live: LiveWindow(start: Date().addingTimeInterval(-500), keystrokes: 412, pointerMoves: 1840, clicks: 38,
                             appSwitches: 9, cameraSeconds: 120),
            protocolVersion: Config.agentProtocolVersion)
    }

    func requestInputMonitoring() async {
        _ = await agent.requestInputMonitoringAccess()
        await refreshStatus()
        // macOS asks only once. After a "no", the switch is in System Settings.
        if agentReachable, status?.inputPermission == false { SystemSettingsLinks.openInputMonitoring() }
    }

    // MARK: Entries

    var usualStartersLabel: String {
        usualStarters.filter(\.isNamed).map(\.label).joined(separator: " + ")
    }

    /// Logs everything in "your usual start" at once (menu bar, notification, shortcut).
    func logUsualStarters(time: Date = Date()) {
        let named = usualStarters.filter(\.isNamed)
        logStarters(named.isEmpty ? [StarterPreset(name: StarterText.unnamed, amount: 0)] : named, time: time)
    }

    func logStarters(_ presets: [StarterPreset], time: Date = Date()) {
        for preset in presets {
            store(LogEvent(time: time, kind: .starter, quantity: preset.amount > 0 ? preset.amount : nil,
                           name: preset.name, amountUnit: preset.unit))
        }
        entriesChanged()
        Reminders.clearStarterQuestions()
        if abs(time.timeIntervalSinceNow) < 15 * 60 {
            offerReactionCheck(reason: "Right after your starter is the best moment for a baseline.")
        }
    }

    private var lastCheckOffer: Date?

    /// Offers a 1-minute reaction check at the moments that say the most.
    func offerReactionCheck(reason: String) {
        guard offerReactionChecks, onboardingDone, !isDemo else { return }
        if let last = lastCheckOffer, Date().timeIntervalSince(last) < Self.checkOfferSpacing { return }
        lastCheckOffer = Date()
        Task { await Reminders.offerReactionCheck(reason: reason) }
    }

    func logEvent(_ kind: EventKind, time: Date = Date(), quantity: Double? = nil, label: String? = nil, note: String? = nil) {
        if kind == .starter {
            logUsualStarters(time: time)
            return
        }
        saveEvent(LogEvent(time: time, kind: kind, quantity: quantity, label: label, note: note))
        if kind == .noStarter { Reminders.clearStarterQuestions() }
        if kind == .waningFelt, abs(time.timeIntervalSinceNow) < 15 * 60 {
            offerReactionCheck(reason: "You noticed it fading. A check now shows whether your reactions agree.")
        }
    }

    func saveEvent(_ event: LogEvent) {
        store(event)
        entriesChanged()
    }

    @discardableResult
    private func store(_ event: LogEvent) -> Bool {
        saving { try $0.upsert(event, id: event.id, time: event.time, into: .event) }
    }

    /// An entry that did not make it into the database must not look saved.
    @discardableResult
    private func saving(_ work: (Database) throws -> Void) -> Bool {
        guard let database else {
            errorMessage = "Not saved: the database is not open."
            return false
        }
        do {
            try work(database)
            return true
        } catch {
            errorMessage = "Could not save this: \(error.localizedDescription)"
            return false
        }
    }

    func deleteEvent(_ event: LogEvent) {
        saving { try $0.delete(id: event.id, from: .event) }
        entriesChanged()
    }

    func logSelfReport(focus: Int, restlessness: Int? = nil, mood: Int? = nil,
                       note: String? = nil, time: Date = Date()) {
        let report = SelfReport(id: UUID(), time: time, focus: focus, note: note,
                                restlessness: restlessness, mood: mood)
        saveSelfReport(report)
    }

    func saveSelfReport(_ report: SelfReport) {
        saving { try $0.upsert(report, id: report.id, time: report.time, into: .selfReport) }
        entriesChanged()
    }

    func deleteSelfReport(_ report: SelfReport) {
        saving { try $0.delete(id: report.id, from: .selfReport) }
        entriesChanged()
    }

    func saveReactionTest(_ result: ReactionTestResult) {
        saving { try $0.upsert(result, id: result.id, time: result.time, into: .reactionTest) }
        entriesChanged()
    }

    func deleteReactionTest(_ result: ReactionTestResult) {
        saving { try $0.delete(id: result.id, from: .reactionTest) }
        entriesChanged()
    }

    private func entriesChanged() {
        revision += 1
        reloadEntries()
        recomputeAnalysis()
    }

    private func reloadEntries() {
        guard let database else { return }
        let since = Date().addingTimeInterval(-Self.analysisLookbackDays * 86_400)
        events = (try? database.fetch(LogEvent.self, from: .event, since: since)) ?? []
        selfReports = (try? database.fetch(SelfReport.self, from: .selfReport, since: since)) ?? []
        reactionTests = (try? database.fetch(ReactionTestResult.self, from: .reactionTest, since: since)) ?? []
        gaps = (try? database.fetch(Gap.self, from: .gap, since: since)) ?? []
    }

    // MARK: Derived entry views

    var starters: [Starter] { events.compactMap(\.asStarter) }
    var recentStarters: [Starter] { starters.sorted { $0.time > $1.time } }
    var lastSelfReport: SelfReport? { selfReports.max { $0.time < $1.time } }

    private var startOfToday: Date { Calendar.current.startOfDay(for: Date()) }
    var todayEvents: [LogEvent] { events.filter { $0.time >= startOfToday }.sorted { $0.time < $1.time } }
    var todayStarters: [Starter] { todayEvents.compactMap(\.asStarter) }
    var todayPoints: [IndexPoint] { analysis.points.filter { $0.time >= startOfToday } }
    var todayGaps: [Gap] { gaps.filter { $0.end >= startOfToday } }
    var todaySelfReports: [SelfReport] { selfReports.filter { $0.time >= startOfToday } }
    var todayReactionTests: [ReactionTestResult] { reactionTests.filter { $0.time >= startOfToday } }

    var todaySentence: String {
        DaySummary.sentence(points: todayPoints, gaps: todayGaps, normalUpper: baseline.indexUpper,
                            hasBaseline: !baseline.stats.isEmpty)
    }

    /// Estimated personal effect window from today's (last) starter.
    var todayEffectWindow: (onset: Date, end: Date, endLower: Date?, endUpper: Date?)? {
        guard let starter = todayStarters.last,
              let onset = analysis.effect.onset, let end = analysis.effect.end else { return nil }
        func at(_ h: Double) -> Date { starter.time.addingTimeInterval(h * 3600) }
        return (at(onset.estimate), at(end.estimate),
                end.lower.isFinite ? at(end.lower) : nil, end.upper.isFinite ? at(end.upper) : nil)
    }

    var starterNames: [String] {
        Array(Set(starters.map(\.name).filter { !$0.isEmpty })).sorted()
    }

    // MARK: Analysis

    private struct AnalysisInput: Sendable {
        var keyboard: [KeyboardWindow]
        var pointer: [PointerWindow]
        var camera: [CameraWindow]
        var context: [ContextWindow]
        var events: [LogEvent]
        var selfReports: [SelfReport]
        var reactionTests: [ReactionTestResult]
        var gaps: [Gap]
        var starters: [Starter] { events.compactMap(\.asStarter) }

        /// Reads and decrypts the lookback. Never on the main thread: two months are
        /// several thousand sealed windows.
        init(database: Database) {
            let since = Date().addingTimeInterval(-AppModel.analysisLookbackDays * 86_400)
            func load<T: Decodable>(_ type: T.Type, _ table: Database.Table) -> [T] {
                (try? database.fetch(type, from: table, since: since)) ?? []
            }
            keyboard = load(KeyboardWindow.self, .windowKeyboard)
            pointer = load(PointerWindow.self, .windowPointer)
            camera = load(CameraWindow.self, .windowCamera)
            context = load(ContextWindow.self, .windowContext)
            events = load(LogEvent.self, .event)
            selfReports = load(SelfReport.self, .selfReport)
            reactionTests = load(ReactionTestResult.self, .reactionTest)
            gaps = load(Gap.self, .gap)
        }

        var rows: [FeatureRow] {
            FeatureExtractor.rows(keyboard: keyboard, pointer: pointer, camera: camera, context: context)
        }
    }

    private var analysisRequested = false
    private var analysisRunning = false
    /// Raised when data or baseline are replaced: results computed before are dropped.
    private var analysisGeneration = 0

    /// One pass at a time; requests during a pass lead to one more pass.
    func recomputeAnalysis() {
        analysisRequested = true
        guard !analysisRunning else { return }
        analysisRunning = true
        Task {
            while analysisRequested {
                analysisRequested = false
                await analyse()
            }
            analysisRunning = false
        }
    }

    private func analyse() async {
        guard let database else { return }
        let current = baseline
        let generation = analysisGeneration
        let result = await Task.detached(priority: .userInitiated) {
            Self.analyse(database: database, baseline: current)
        }.value
        guard generation == analysisGeneration else { return }
        baseline = result.baseline
        analysis = result.snapshot
        storage = result.storage
    }

    private nonisolated static func analyse(database: Database, baseline current: Baseline)
        -> (baseline: Baseline, snapshot: AnalysisSnapshot, storage: StorageStats) {
        let input = AnalysisInput(database: database)
        let rows = input.rows
        let baseline = current.needsRebuild()
            ? BaselineBuilder.build(rows: rows, starters: input.starters, weights: current.weights,
                                    weightHistory: current.weightHistory,
                                    routineStart: RoutineBuilder.currentStart(starters: input.starters))
            : current
        let points = DriftIndex.points(rows: rows, baseline: baseline)
        let days = DayBuilder.build(points: points, events: input.events, selfReports: input.selfReports,
                                    reactionTests: input.reactionTests, cameraWindows: input.camera,
                                    gaps: input.gaps)
        let snapshot = AnalysisSnapshot(
            points: points,
            rows: rows,
            days: days,
            signals: SignalBuilder.build(rows: rows, baseline: baseline),
            effect: PatternAnalysis.effectWindow(days: days, normalUpper: baseline.indexUpper),
            tracking: TrackingVerdict.evaluate(points: points, reactionTests: input.reactionTests,
                                               selfReports: input.selfReports),
            cameraCheck: CameraCheck.evaluate(rows: rows, baseline: baseline, reactionTests: input.reactionTests,
                                              selfReports: input.selfReports),
            curve: CurveBuilder.build(points: points, starters: input.starters, baseline: baseline),
            context: input.context,
            camera: input.camera,
            computedAt: Date())
        return (baseline, snapshot, storageStats(database))
    }

    private nonisolated static func storageStats(_ database: Database) -> StorageStats {
        let windowTables: [Database.Table] = [.windowKeyboard, .windowPointer, .windowCamera, .windowContext]
        let entryTables: [Database.Table] = [.event, .selfReport, .reactionTest]
        return StorageStats(
            windows: windowTables.reduce(0) { $0 + database.count($1) },
            entries: entryTables.reduce(0) { $0 + database.count($1) },
            bytes: database.fileSize,
            oldest: (windowTables + entryTables).compactMap { database.oldestTime($0) }.min(),
            newestWindow: windowTables.compactMap { database.newestTime($0) }.max())
    }

    /// Nightly: retention, adapt weights, rebuild baseline, back up the database.
    func runNightlyJobs() async {
        guard let database, !nightlyRunning, !isDeleting else { return }
        nightlyRunning = true
        defer { nightlyRunning = false }
        let previous = baseline
        let generation = analysisGeneration
        let cutoff = retentionDays > 0 ? Date().addingTimeInterval(-Double(retentionDays) * 86_400) : nil

        let (rebuilt, retentionError) = await Task.detached(priority: .utility) {
            var failure: String?
            do {
                if let cutoff { try database.deleteOlder(than: cutoff) }
            } catch {
                failure = "Old data could not be deleted: \(error.localizedDescription)"
            }
            let input = AnalysisInput(database: database)
            let rows = input.rows
            let routineStart = RoutineBuilder.currentStart(starters: input.starters)
            let draft = BaselineBuilder.build(rows: rows, starters: input.starters, weights: previous.weights,
                                              routineStart: routineStart)
            let result = WeightAdapter.adapt(rows: rows, baseline: draft,
                                             reactionTests: input.reactionTests, selfReports: input.selfReports)
            return (BaselineBuilder.build(rows: rows, starters: input.starters, weights: result.weights,
                                          weightHistory: WeightAdapter.appendHistory(previous.weightHistory, result.snapshot),
                                          routineStart: routineStart), failure)
        }.value

        // Everything was deleted meanwhile: do not bring a baseline back.
        guard generation == analysisGeneration else { return }
        analysisGeneration += 1
        baseline = rebuilt
        let backupError = await Task.detached(priority: .utility) { () -> String? in
            do {
                try database.upsert(rebuilt, id: Baseline.storageID, time: rebuilt.computedAt, into: .baseline)
                try database.backup()
                return nil
            } catch {
                return "The nightly backup failed: \(error.localizedDescription)"
            }
        }.value
        if let problem = retentionError ?? backupError { errorMessage = problem }
        lastNightlyRun = Date()
        reloadEntries()
        recomputeAnalysis()
    }

    private var nightlyRunning = false

    private var lastNightlyRun: Date? {
        get { UserDefaults.standard.object(forKey: "lastNightlyRun") as? Date }
        set { save(newValue, "lastNightlyRun") }
    }

    private func scheduleNightlyJobs() {
        let scheduler = NSBackgroundActivityScheduler(identifier: "io.github.happylittlepete.takt.nightly")
        scheduler.repeats = true
        scheduler.interval = 24 * 60 * 60
        scheduler.tolerance = 4 * 60 * 60
        scheduler.qualityOfService = .background
        scheduler.schedule { @Sendable completion in
            Task { @MainActor in
                await AppModel.shared.runNightlyJobs()
                completion(.finished)
            }
        }
        nightly = scheduler
    }

    // MARK: Periodic checks

    private var noonAskedDay: Date? {
        get { UserDefaults.standard.object(forKey: "noonAskedDay") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "noonAskedDay") }
    }

    /// "How did today start?" once per day after `noonHour`, only if nothing was logged.
    func periodicChecks() async {
        loginItem.refresh()
        await refreshStatus()
        notificationsAllowed = await Reminders.allowed()
        await warnIfNeeded()
        await weeklyReviewIfDue()
        if Date().timeIntervalSince(lastNightlyRun ?? .distantPast) > Self.nightlyOverdue { await runNightlyJobs() }
        guard noonCheckEnabled, onboardingDone else { return }
        let now = Date()
        guard Calendar.current.component(.hour, from: now) >= noonHour,
              noonAskedDay != startOfToday else { return }
        reloadEntries()
        let answered = todayEvents.contains { $0.kind == .starter || $0.kind == .noStarter }
        guard !answered else { return }
        noonAskedDay = startOfToday
        await Reminders.postNoonQuestion()
    }

    private var lastWeeklyReviewDay: Date? {
        get { UserDefaults.standard.object(forKey: "lastWeeklyReviewDay") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "lastWeeklyReviewDay") }
    }

    /// Sunday from 18:00: "Your week in three sentences", once.
    private func weeklyReviewIfDue() async {
        guard weeklyReviewEnabled, onboardingDone, !isDemo else { return }
        let calendar = Calendar.current
        let now = Date()
        guard calendar.component(.weekday, from: now) == 1, calendar.component(.hour, from: now) >= 18,
              lastWeeklyReviewDay != startOfToday else { return }
        lastWeeklyReviewDay = startOfToday
        let body = WeeklyReview.text(days: analysis.days, normalUpper: baseline.indexUpper,
                                     tracking: analysis.tracking, now: now)
        await Reminders.postWeeklyReview(body: body)
    }

    // MARK: Inbox file

    /// Name of the chosen inbox file, for display.
    private(set) var inboxFileName: String? = InboxFile.fileName
    private(set) var inboxLastImport: (date: Date, count: Int)?

    func chooseInboxFile() {
        guard !isDemo else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose the inbox file"
        panel.message = "Takt reads this one file, read-only. Lines your Shortcuts append become entries."
        panel.allowedContentTypes = [.plainText, .commaSeparatedText]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try InboxFile.choose(url)
            inboxFileName = url.lastPathComponent
            importInbox()
        } catch {
            errorMessage = "Could not remember the inbox file: \(error.localizedDescription)"
        }
    }

    func forgetInboxFile() {
        guard !isDemo else { return }
        InboxFile.forget()
        inboxFileName = nil
        inboxLastImport = nil
    }

    /// Reads new lines from the inbox file (on every sync and when chosen).
    func importInbox() {
        guard !isDemo, InboxFile.isSet, database != nil else { return }
        let lines = InboxFile.readNewLines()
        guard !lines.isEmpty else { return }
        var saved: [InboxLine] = []
        for line in lines {
            switch line {
            case .event(let event):
                guard store(event) else { continue }
                saved.append(line)
                if event.kind == .starter || event.kind == .noStarter,
                   Calendar.current.isDateInToday(event.time) {
                    Reminders.clearStarterQuestions()
                }
            case .checkIn(let time, let focus, let id):
                let report = SelfReport(id: id, time: time, focus: focus, note: "inbox")
                if saving({ try $0.upsert(report, id: report.id, time: report.time, into: .selfReport) }) {
                    saved.append(line)
                }
            }
        }
        // The others are tried again with the next sync.
        InboxFile.markImported(saved)
        guard !saved.isEmpty else { return }
        inboxLastImport = (Date(), saved.count)
        entriesChanged()
    }

    // MARK: Quiet run

    /// Curves stay hidden until the quiet run ends, the tracking check has a
    /// verdict, or you choose to see them.
    var isQuietRun: Bool {
        guard !isDemo, !revealCurves, let start = quietRunStart else { return false }
        guard analysis.tracking.verdict == .unclear else { return false }
        return Date() < start.addingTimeInterval(Double(Self.quietRunDays) * 86_400)
    }

    /// Day of the quiet run, starting at 1.
    var quietRunDay: Int {
        guard let start = quietRunStart else { return 1 }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: start),
                                                   to: startOfToday).day ?? 0
        return min(Self.quietRunDays, days + 1)
    }

    /// Days with at least one Drift window.
    var capturedDayCount: Int { analysis.days.filter { !$0.points.isEmpty }.count }

    // MARK: Data management

    /// Reads and encodes in the background: a year of windows takes a while.
    func exportJSON() async {
        guard let database, !isMovingData, !isDeleting else { return }
        isMovingData = true
        defer { isMovingData = false }
        let baseline = baseline, settings = privateSettings
        do {
            let json = try await Task.detached(priority: .userInitiated) {
                try ExportBundle(database: database, baseline: baseline, settings: settings).json()
            }.value
            Exporter.exportJSON(json)
        } catch {
            errorMessage = "Nothing was exported: \(error.localizedDescription)"
        }
    }

    /// Adds an export to what is here, for example after moving to another Mac. Rows that
    /// are already there stay as they are, so importing twice changes nothing.
    func importJSON() async {
        guard let database, !isMovingData else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a Takt export"
        panel.message = "A file from “Everything as JSON”. Takt adds what is missing here and changes nothing else."
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url, !isDeleting else { return }
        isMovingData = true
        importMessage = nil
        defer { isMovingData = false }
        do {
            let (bundle, added) = try await Task.detached(priority: .userInitiated) {
                let bundle = try ExportBundle(json: Data(contentsOf: url))
                return (bundle, try database.add(bundle))
            }.value
            if usualStarters.isEmpty { usualStarters = bundle.usualStarters }
            if reportQuestions.isEmpty { reportQuestions = bundle.reportQuestions ?? "" }
            if baseline.stats.isEmpty, let imported = bundle.baseline {
                baseline = imported
                saving { try $0.upsert(imported, id: Baseline.storageID, time: imported.computedAt, into: .baseline) }
            }
            importMessage = added == 0 ? "Nothing new in this file." : "\(added) windows and entries added."
            entriesChanged()
        } catch is DecodingError {
            errorMessage = "Nothing was imported: this file is not a Takt export."
        } catch {
            errorMessage = "Nothing was imported: \(error.localizedDescription)"
        }
    }

    func exportCSV() {
        Exporter.exportCSV(points: analysis.points)
    }

    /// Deletes everything: app database, backups, what the agent has not handed over yet,
    /// and what you typed outside the log (usual starters, report questions).
    func deleteAllData() async {
        guard !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        // Whatever is already running would write after the deletion: a sync its windows, an
        // import its rows, the nightly job a backup.
        if let running = syncTask { await running.value }
        while nightlyRunning || isMovingData { try? await Task.sleep(for: .milliseconds(100)) }
        importMessage = nil
        // The demo has no agent. The one that answers belongs to the real app.
        if !isDemo, await !agent.discardPendingData() {
            agentDiscardDue = true
            errorMessage = "The sensor agent does not answer. What it still holds is deleted as soon as it does."
        }
        analysisGeneration += 1
        do {
            guard let database else { throw DatabaseError.open("not open") }
            try database.deleteAll()
        } catch {
            errorMessage = "Deleting failed, some data may still be there: \(error.localizedDescription)"
        }
        privateSettings = PrivateSettings()
        if !isDemo { PrivateSettings.removeFormer(from: .standard) }
        baseline = .empty
        analysis = .empty
        events = []
        selfReports = []
        reactionTests = []
        gaps = []
        revision += 1
        storage = database.map(Self.storageStats)
    }

    // MARK: Presentation

    /// The logo as it looks right now: one tick per sensor that is on.
    var menuBarIcon: MenuBarIcon {
        guard agentReachable, let status else { return MenuBarIcon(state: .attention) }
        let state: MenuBarIcon.State = switch status.state {
        case .recording: .recording
        case .paused: .paused
        case .gap: .gap
        case .permissionMissing: .attention
        }
        return MenuBarIcon(state: state, keyboard: sensors.keyboard, pointer: sensors.pointer,
                           appSwitches: sensors.appSwitches, camera: cameraConfig.isOn,
                           cameraSampling: status.cameraSampling)
    }

    var statusText: String {
        guard agentReachable, let status else { return "Sensor agent not reachable" }
        switch status.state {
        case .recording: return "Recording"
        case .paused:
            if let until = status.pausedUntil {
                return "Paused until \(until.formatted(date: Calendar.current.isDateInToday(until) ? .omitted : .abbreviated, time: .shortened))"
            }
            return "Paused"
        case .gap: return "Gap: \(status.gapReason?.shortLabel ?? "unknown")"
        case .permissionMissing: return "Input Monitoring not allowed"
        }
    }

    var cameraStatusText: String {
        guard let status else { return "unknown" }
        if status.cameraSampling { return "measuring now" }
        let pause = status.cameraPauseReason
        if cameraConfig.isOn, pause?.isIntended != true, pause != .externalDisplay {
            if let trouble = status.cameraTrouble, trouble.isCurrent(Date()) { return trouble.kind.label }
            if let problem = status.cameraProblem { return problem.label }
        }
        if let reason = pause {
            return reason == .off ? "off" : "paused: \(reason.label)"
        }
        return "ready"
    }
}
