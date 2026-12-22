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
    var curve: DailyCurve
    var context: [ContextWindow]
    var camera: [CameraWindow]
    var computedAt: Date

    static let empty = AnalysisSnapshot(
        points: [], rows: [], days: [], signals: [],
        effect: EffectWindowEstimate(onset: nil, end: nil, days: 0),
        tracking: TrackingCheck(verdict: .unclear, correlation: nil, pairs: 0, days: 0,
                                checkInsNeeded: TrackingVerdict.minimumPairs, daysNeeded: TrackingVerdict.minimumDays),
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
    /// `Takt --demo`: a simulated month in a throwaway database. No agent, no
    /// reminders, nothing written to the real database. Used for screenshots.
    let isDemo = CommandLine.arguments.contains("--demo")

    private(set) var database: Database?
    private(set) var status: AgentStatus?
    private(set) var agentReachable = false
    private(set) var lastSync: Date?
    private(set) var errorMessage: String?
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
        didSet {
            guard !isDemo else { return }
            save((try? JSONEncoder().encode(usualStarters)) ?? Data(), "usualStarters")
        }
    }
    /// 0 = keep everything.
    var retentionDays: Int { didSet { save(retentionDays, "retentionDays") } }
    var hotKeyEnabled: Bool { didSet { save(hotKeyEnabled, "hotKeyEnabled"); HotKey.shared.setEnabled(hotKeyEnabled) } }
    /// Set when the welcome window is finished. Until then Takt asks for nothing.
    var onboardingDone: Bool { didSet { save(onboardingDone, "onboardingDone") } }
    /// Start of the quiet run: curves stay hidden for `quietRunDays` (or until the
    /// tracking check has a verdict), so watching the curve cannot shape the data.
    var quietRunStart: Date? { didSet { UserDefaults.standard.set(quietRunStart, forKey: "quietRunStart") } }
    /// The user chose to see curves during the quiet run.
    var revealCurves: Bool { didSet { save(revealCurves, "revealCurves") } }
    var weeklyReviewEnabled: Bool { didSet { save(weeklyReviewEnabled, "weeklyReviewEnabled") } }
    /// Offer a 1-minute reaction check right after a starter and after "Feeling it fade".
    var offerReactionChecks: Bool { didSet { save(offerReactionChecks, "offerReactionChecks") } }
    /// Labs: show camera controls outside Sensors & Privacy.
    var labsCameraVisible: Bool { didSet { save(labsCameraVisible, "labsCameraVisible") } }

    static let analysisLookbackDays = 60.0
    static let quietRunDays = 28
    /// No second reaction-check offer within this time.
    static let checkOfferSpacing: TimeInterval = 2 * 3600
    static let syncInterval: TimeInterval = 15 * 60
    static let checkInterval: TimeInterval = 5 * 60
    /// Long enough for launchd to start the agent on demand.
    static let healthTimeout: Duration = .seconds(5)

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
        usualStarters = Self.storedStarters(d)
        retentionDays = d.object(forKey: "retentionDays") as? Int ?? 0
        hotKeyEnabled = d.object(forKey: "hotKeyEnabled") as? Bool ?? true
        onboardingDone = d.bool(forKey: "onboardingDone")
        quietRunStart = d.object(forKey: "quietRunStart") as? Date
        revealCurves = d.bool(forKey: "revealCurves")
        weeklyReviewEnabled = d.object(forKey: "weeklyReviewEnabled") as? Bool ?? true
        offerReactionChecks = d.object(forKey: "offerReactionChecks") as? Bool ?? true
        labsCameraVisible = d.bool(forKey: "labsCameraVisible")
    }

    private static func storedStarters(_ d: UserDefaults) -> [StarterPreset] {
        if let data = d.data(forKey: "usualStarters") {
            return (try? JSONDecoder().decode([StarterPreset].self, from: data)) ?? []
        }
        // Early versions remembered a single entry.
        guard let name = d.string(forKey: "lastPreparation"), !name.isEmpty else { return [] }
        return [StarterPreset(name: name, amount: d.object(forKey: "lastDoseMg") as? Double ?? 0)]
    }

    private func save(_ value: Any, _ key: String) { UserDefaults.standard.set(value, forKey: key) }

    // MARK: Lifecycle

    func start() {
        if isDemo {
            openDemoDatabase()
            Task { await sync() }
            return
        }
        openDatabase()
        loginItem.refresh()
        // Before the welcome window is done, Takt registers and asks for nothing.
        if onboardingDone, loginItem.status == .notRegistered || loginItem.status == .notFound {
            loginItem.register()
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
    func finishOnboarding() {
        onboardingDone = true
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
            database = try Database(directory: try Database.defaultDirectory(), sealer: sealer)
            if let stored = try database?.fetch(Baseline.self, from: .baseline, since: .distantPast).last {
                baseline = stored
            }
        } catch {
            errorMessage = "Could not open the database: \(error.localizedDescription)"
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
                camera: [],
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

    /// Pull finished windows from the agent, store them, then acknowledge.
    func sync() async {
        if isDemo {
            reloadEntries()
            recomputeAnalysis()
            return
        }
        importInbox()
        let status = await agent.status()
        self.status = status
        agentReachable = status != nil
        loginItem.refresh()
        guard status != nil, let database else {
            reloadEntries()
            recomputeAnalysis()
            return
        }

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
        if !stored.isEmpty { await agent.acknowledge(stored) }
        lastSync = Date()
        self.status = await agent.status()
        unsavedWindows = self.status?.pendingBatches ?? 0
        reloadEntries()
        recomputeAnalysis()
    }

    // MARK: Health check

    var health: HealthCheck {
        if isDemo {
            return HealthCheck(items: [.init(title: "Demo", state: .ok, detail: "A simulated month, no sensor agent.")])
        }
        return HealthCheck.evaluate(.init(
            onboardingDone: onboardingDone, agentRegistered: loginItem.isEnabled, agentReachable: agentReachable,
            status: status, databaseOpen: database != nil, unsavedWindows: unsavedWindows,
            lastWindow: storage?.newestWindow, notificationsAllowed: notificationsAllowed))
    }

    /// Runs when the squirrel is clicked: ask the agent, fetch and save what is waiting.
    func checkHealth() async {
        guard !isCheckingHealth else { return }
        isCheckingHealth = true
        defer { isCheckingHealth = false }
        if !isDemo {
            loginItem.refresh()
            notificationsAllowed = await Reminders.allowed()
            // A hung agent never replies, so do not wait for it in `sync`.
            guard await agent.status(timeout: Self.healthTimeout) != nil else {
                agentReachable = false
                healthCheckedAt = Date()
                return
            }
        }
        await sync()
        healthCheckedAt = Date()
    }

    func refreshStatus() async {
        status = await agent.status()
        agentReachable = status != nil
    }

    func setPaused(_ paused: Bool, until: Date? = nil) async {
        await agent.setPause(paused, until: until)
        await refreshStatus()
    }

    func setCameraEnabled(_ enabled: Bool) async {
        await agent.setCameraEnabled(enabled)
        await refreshStatus()
    }

    var cameraConfig: CameraConfig { status?.camera ?? .default }

    func setCameraConfig(_ config: CameraConfig) async {
        await agent.setCameraConfig(config)
        await refreshStatus()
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
        await agent.setSensors(settings)
        await refreshStatus()
    }

    func cameraPreview() async -> CameraPreview? {
        await agent.cameraPreview()
    }

    func requestInputMonitoring() async {
        _ = await agent.requestInputMonitoringAccess()
        await refreshStatus()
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

    private func store(_ event: LogEvent) {
        do {
            try database?.upsert(event, id: event.id, time: event.time, into: .event)
        } catch {
            errorMessage = "Could not save the entry: \(error.localizedDescription)"
        }
    }

    func deleteEvent(_ event: LogEvent) {
        try? database?.delete(id: event.id, from: .event)
        entriesChanged()
    }

    func logSelfReport(focus: Int, restlessness: Int? = nil, mood: Int? = nil,
                       note: String? = nil, time: Date = Date()) {
        let report = SelfReport(id: UUID(), time: time, focus: focus, note: note,
                                restlessness: restlessness, mood: mood)
        saveSelfReport(report)
    }

    func saveSelfReport(_ report: SelfReport) {
        try? database?.upsert(report, id: report.id, time: report.time, into: .selfReport)
        entriesChanged()
    }

    func deleteSelfReport(_ report: SelfReport) {
        try? database?.delete(id: report.id, from: .selfReport)
        entriesChanged()
    }

    func saveReactionTest(_ result: ReactionTestResult) {
        try? database?.upsert(result, id: result.id, time: result.time, into: .reactionTest)
        entriesChanged()
    }

    func deleteReactionTest(_ result: ReactionTestResult) {
        try? database?.delete(id: result.id, from: .reactionTest)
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
    }

    private func loadInput(since: Date) -> AnalysisInput? {
        guard let database else { return nil }
        return AnalysisInput(
            keyboard: (try? database.fetch(KeyboardWindow.self, from: .windowKeyboard, since: since)) ?? [],
            pointer: (try? database.fetch(PointerWindow.self, from: .windowPointer, since: since)) ?? [],
            camera: (try? database.fetch(CameraWindow.self, from: .windowCamera, since: since)) ?? [],
            context: (try? database.fetch(ContextWindow.self, from: .windowContext, since: since)) ?? [],
            events: (try? database.fetch(LogEvent.self, from: .event, since: since)) ?? [],
            selfReports: (try? database.fetch(SelfReport.self, from: .selfReport, since: since)) ?? [],
            reactionTests: (try? database.fetch(ReactionTestResult.self, from: .reactionTest, since: since)) ?? [],
            gaps: (try? database.fetch(Gap.self, from: .gap, since: since)) ?? [])
    }

    func recomputeAnalysis() {
        let since = Date().addingTimeInterval(-Self.analysisLookbackDays * 86_400)
        guard let input = loadInput(since: since) else { return }
        let currentBaseline = baseline
        refreshStorageStats()

        Task.detached(priority: .utility) {
            let rows = FeatureExtractor.rows(keyboard: input.keyboard, pointer: input.pointer,
                                             camera: input.camera, context: input.context)
            // First run, or baseline older than two days (nightly job missed): rebuild now.
            let effective = currentBaseline.stats.isEmpty
                || Date().timeIntervalSince(currentBaseline.computedAt) > 2 * 86_400
                ? BaselineBuilder.build(rows: rows, starters: input.starters, weights: currentBaseline.weights,
                                        weightHistory: currentBaseline.weightHistory,
                                        routineStart: RoutineBuilder.currentStart(starters: input.starters))
                : currentBaseline
            let points = DriftIndex.points(rows: rows, baseline: effective)
            let days = DayBuilder.build(points: points, events: input.events, selfReports: input.selfReports,
                                        reactionTests: input.reactionTests, cameraWindows: input.camera,
                                        gaps: input.gaps)
            let snapshot = AnalysisSnapshot(
                points: points,
                rows: rows,
                days: days,
                signals: SignalBuilder.build(rows: rows, baseline: effective),
                effect: PatternAnalysis.effectWindow(days: days, normalUpper: effective.indexUpper),
                tracking: TrackingVerdict.evaluate(points: points, reactionTests: input.reactionTests,
                                                   selfReports: input.selfReports),
                curve: CurveBuilder.build(points: points, starters: input.starters, baseline: effective),
                context: input.context,
                camera: input.camera,
                computedAt: Date())

            await MainActor.run {
                let model = AppModel.shared
                model.baseline = effective
                model.analysis = snapshot
            }
        }
    }

    private func refreshStorageStats() {
        guard let database else { return }
        let windowTables: [Database.Table] = [.windowKeyboard, .windowPointer, .windowCamera, .windowContext]
        let entryTables: [Database.Table] = [.event, .selfReport, .reactionTest]
        let oldest = (windowTables + entryTables).compactMap { database.oldestTime($0) }.min()
        storage = StorageStats(
            windows: windowTables.reduce(0) { $0 + database.count($1) },
            entries: entryTables.reduce(0) { $0 + database.count($1) },
            bytes: database.fileSize,
            oldest: oldest,
            newestWindow: windowTables.compactMap { database.newestTime($0) }.max())
    }

    /// Nightly: retention, adapt weights, rebuild baseline, back up the database.
    func runNightlyJobs() async {
        guard let database else { return }
        if retentionDays > 0 {
            try? database.deleteOlder(than: Date().addingTimeInterval(-Double(retentionDays) * 86_400))
        }
        let since = Date().addingTimeInterval(-Self.analysisLookbackDays * 86_400)
        guard let input = loadInput(since: since) else { return }
        let previous = baseline

        let rebuilt = await Task.detached(priority: .background) {
            let rows = FeatureExtractor.rows(keyboard: input.keyboard, pointer: input.pointer,
                                             camera: input.camera, context: input.context)
            let routineStart = RoutineBuilder.currentStart(starters: input.starters)
            let draft = BaselineBuilder.build(rows: rows, starters: input.starters, weights: previous.weights,
                                              routineStart: routineStart)
            let result = WeightAdapter.adapt(rows: rows, baseline: draft,
                                             reactionTests: input.reactionTests, selfReports: input.selfReports)
            return BaselineBuilder.build(rows: rows, starters: input.starters, weights: result.weights,
                                         weightHistory: WeightAdapter.appendHistory(previous.weightHistory, result.snapshot),
                                         routineStart: routineStart)
        }.value

        baseline = rebuilt
        try? database.insert(rebuilt, id: Baseline.storageID, time: rebuilt.computedAt, into: .baseline, replace: true)
        try? database.backup()
        reloadEntries()
        recomputeAnalysis()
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
        await refreshStatus()
        notificationsAllowed = await Reminders.allowed()
        await weeklyReviewIfDue()
        guard noonCheckEnabled else { return }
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
        InboxFile.forget()
        inboxFileName = nil
        inboxLastImport = nil
    }

    /// Reads new lines from the inbox file (on every sync and when chosen).
    func importInbox() {
        guard !isDemo, InboxFile.isSet, database != nil else { return }
        let lines = InboxFile.readNewLines()
        guard !lines.isEmpty else { return }
        for line in lines {
            switch line {
            case .event(let event):
                try? database?.upsert(event, id: event.id, time: event.time, into: .event)
                if event.kind == .starter || event.kind == .noStarter,
                   Calendar.current.isDateInToday(event.time) {
                    Reminders.clearStarterQuestions()
                }
            case .checkIn(let time, let focus, let id):
                let report = SelfReport(id: id, time: time, focus: focus, note: "inbox")
                try? database?.upsert(report, id: report.id, time: report.time, into: .selfReport)
            }
        }
        inboxLastImport = (Date(), lines.count)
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

    func exportJSON() {
        guard let database else { return }
        let all = Date.distantPast
        Exporter.exportJSON(.init(
            exportedAt: Date(),
            keyboard: (try? database.fetch(KeyboardWindow.self, from: .windowKeyboard, since: all)) ?? [],
            pointer: (try? database.fetch(PointerWindow.self, from: .windowPointer, since: all)) ?? [],
            camera: (try? database.fetch(CameraWindow.self, from: .windowCamera, since: all)) ?? [],
            context: (try? database.fetch(ContextWindow.self, from: .windowContext, since: all)) ?? [],
            gaps: (try? database.fetch(Gap.self, from: .gap, since: all)) ?? [],
            events: (try? database.fetch(LogEvent.self, from: .event, since: all)) ?? [],
            selfReports: (try? database.fetch(SelfReport.self, from: .selfReport, since: all)) ?? [],
            reactionTests: (try? database.fetch(ReactionTestResult.self, from: .reactionTest, since: all)) ?? [],
            baseline: baseline.stats.isEmpty ? nil : baseline,
            usualStarters: usualStarters,
            reportQuestions: UserDefaults.standard.string(forKey: Self.reportQuestionsKey)))
    }

    func exportCSV() {
        Exporter.exportCSV(points: analysis.points)
    }

    static let reportQuestionsKey = "reportQuestions"

    /// Deletes everything: app database, backups, the agent's pending outbox, and
    /// what you typed outside the log (usual starters, report questions).
    func deleteAllData() async {
        await agent.discardPendingData()
        try? database?.deleteAll()
        usualStarters = []
        for key in [Self.reportQuestionsKey, "lastPreparation", "lastDoseMg"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        baseline = .empty
        analysis = .empty
        events = []
        selfReports = []
        reactionTests = []
        gaps = []
        revision += 1
        refreshStorageStats()
    }

    // MARK: Presentation

    var menuBarGlyph: MenuBarGlyph {
        if isDemo { return .recording }
        guard agentReachable, let status else { return .attention }
        switch status.state {
        case .recording: return status.cameraSampling ? .cameraSampling : .recording
        case .paused: return .paused
        case .gap: return .gap
        case .permissionMissing: return .attention
        }
    }

    var statusText: String {
        if isDemo { return "Demo: a simulated month" }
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
        if status.cameraSampling { return "sampling now" }
        if let reason = status.cameraPauseReason {
            return reason == .off ? "off" : "paused: \(reason.label)"
        }
        return "ready"
    }
}
