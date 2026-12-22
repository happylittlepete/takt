import Foundation

// MARK: - Input classification
// None of these types has a field that could hold a key code or a character.

enum KeyCategory: UInt8, Codable, Sendable, CaseIterable {
    case character      // letters, digits, punctuation
    case space
    case delete         // backspace, forward delete
    case enter
    case navigation     // arrows, home/end, page up/down
    case modifier       // shift, cmd, option, ctrl, caps, fn
    case shortcut       // any key while cmd or ctrl is held
    case undo           // cmd-Z: taking something back, like delete
    case other          // tab, escape, function keys
}

/// Which device produced the input, attributed per event via IOHIDManager.
/// "unknown" when attribution is unavailable (e.g. IOHIDManager could not open).
enum DeviceClass: UInt8, Codable, Sendable, CaseIterable {
    case builtIn
    case external
    case unknown
}

enum AppCategory: UInt8, Codable, Sendable, CaseIterable {
    case writing
    case coding
    case communication
    case browser
    case other

    var label: String {
        switch self {
        case .writing: "Writing"
        case .coding: "Coding"
        case .communication: "Communication"
        case .browser: "Browser"
        case .other: "Other"
        }
    }
}

enum GapReason: String, Codable, Sendable, CaseIterable {
    case paused
    case screenLocked
    case sleep
    case userSwitched
    case secureInput
    case tapDisabled
    case permissionMissing
    case agentRestart

    var label: String {
        switch self {
        case .paused: "Paused"
        case .screenLocked: "Screen locked"
        case .sleep: "Mac asleep"
        case .userSwitched: "Other user signed in"
        case .secureInput: "Password field"
        case .tapDisabled: "Capture interrupted"
        case .permissionMissing: "Permission missing"
        case .agentRestart: "Sensor restarted"
        }
    }
}

// MARK: - Window metrics (the only thing that is ever persisted)

struct KeyboardWindow: Codable, Sendable, Identifiable, Hashable {
    var id: UUID
    var start: Date
    var duration: TimeInterval
    var device: DeviceClass
    var appCategory: AppCategory
    var keystrokes: Int
    var holdMedianMs: Double
    var holdSpreadMs: Double          // scaled MAD
    var pauseP25Ms: Double
    var pauseP50Ms: Double
    var pauseP75Ms: Double
    var pauseP90Ms: Double
    var longPauseShare: Double        // share of inter-key pauses >= 2 s
    var deleteRate: Double            // deletes / keystrokes
    var meanBurstLength: Double       // keystrokes between pauses >= 2 s
    var duringCall: Bool

    // Phase 1 (optional: older rows do not have them).
    /// Inter-key intervals inside a burst (pause < 2 s), ms.
    var ikiMedianMs: Double? = nil
    var ikiMadMs: Double? = nil
    /// Coefficient of variation of in-burst intervals (SD / mean).
    var ikiCV: Double? = nil
    /// P90 / P50 of in-burst intervals: how heavy the slow tail is.
    var ikiTailRatio: Double? = nil
    /// Median pause before the first key after a space (planning, word finding).
    var preWordPauseMs: Double? = nil
    /// Median pause between two character keys (motor rhythm).
    var intraWordPauseMs: Double? = nil
    /// Mean length of consecutive delete runs.
    var correctionDepth: Double? = nil
    /// Share of delete runs with 5 or more deletes ("start the sentence again").
    var longCorrectionShare: Double? = nil

    // Corrections, second version: held and word-wise deletes and undo count too.
    /// Set from version 2 on; run lengths of older windows missed held deletes.
    var metrics: Int? = nil
    /// Share of all key activity that takes something back (deletes, held deletes, undo).
    var correctionLoad: Double? = nil
    /// Corrections that start within a few keys of the last one, per 100 keystrokes.
    var restartRate: Double? = nil
    /// Undo per 100 keystrokes.
    var undoRate: Double? = nil
    /// Median time from the last delete of a run to the next letter.
    var correctionPauseMs: Double? = nil

    static let currentMetrics = 2
}

struct PointerWindow: Codable, Sendable, Identifiable, Hashable {
    var id: UUID
    var start: Date
    var duration: TimeInterval
    var device: DeviceClass
    var appCategory: AppCategory
    var moveEvents: Int
    var speedPxPerSec: Double
    var pathEfficiency: Double        // "accuracy": straight distance / travelled path before a click
    var directionChangesPer1000Px: Double
    var clicks: Int
    var misclicks: Int                // quick corrective re-clicks
    var scrollShare: Double
    var duringCall: Bool

    // Phase 1 (optional).
    /// Scroll direction reversals per 100 scroll events (searching, re-reading).
    var scrollReversalRate: Double? = nil
    /// Share of aimed clicks where the pointer went past the target first.
    var overshootShare: Double? = nil
    /// Median number of corrective sub-movements before a click.
    var submovementsMedian: Double? = nil
    /// Median share of the approach time spent in the last 10 % of the distance.
    var brakingShare: Double? = nil
    /// Median pointer path (px) in the 300 ms before a click while nearly at rest.
    var restJitterPx: Double? = nil

    // Movement between clicks (trackpad or mouse), second version.
    /// Set from version 2 on; older windows counted the trackpad's coasting as scrolling.
    var metrics: Int? = nil
    /// Share of movements that end in neither a click nor a scroll.
    var aimlessShare: Double? = nil
    /// Short stops (0.1–0.5 s) in the middle of a movement, per 1000 px.
    var hesitationsPer1000Px: Double? = nil
    /// Coefficient of variation of the speed from one movement to the next.
    var paceCV: Double? = nil

    static let currentMetrics = 2
}

struct CameraWindow: Codable, Sendable, Identifiable, Hashable {
    var id: UUID
    var start: Date
    var duration: TimeInterval
    var coverage: Double              // share of the window with camera measurement
    var noFaceShare: Double
    var lookAwayShare: Double
    var lookAwayCount: Int
    var lookAwayMeanDurationSec: Double
    var returnTimeMedianSec: Double
    var headUnrestDeg: Double
    var blinkRatePerMin: Double

    // Phase 1 / camera phase 2 (optional).
    /// Share of measured time without a face for >= 5 s in a row: away from the desk.
    var absenceShare: Double? = nil
    /// Look-away share computed only while present (absence excluded).
    var presentLookAwayShare: Double? = nil
    /// Median face width as share of the image width (distance to the screen).
    var faceSizeMedian: Double? = nil
    /// Median head pitch relative to the saved sitting position, degrees (positive = leaning in/down).
    var relativePitchDeg: Double? = nil
    var relativeYawDeg: Double? = nil

    // Gaze (optional: head-only windows do not have them).
    /// Share of face frames measured with head and eyes; 0 = head angle alone.
    var eyesUsedShare: Double? = nil
    /// Spread of the direction of view while on the screen, degrees.
    var gazeSpreadDeg: Double? = nil
    /// Share of the time at the desk spent looking below the screen (phone, notes, keys).
    var lookDownShare: Double? = nil
    /// Share of the time at the desk with the eyes closed for 0.5 s or longer.
    var eyesClosedShare: Double? = nil
}

/// Work context of one window, across all devices and programs.
struct ContextWindow: Codable, Sendable, Identifiable, Hashable {
    var id: UUID
    var start: Date
    var duration: TimeInterval
    /// Seconds with input activity (gaps between events < 10 s).
    var activeSeconds: Double
    var appSwitches: Int
    /// Median time in one program before switching, seconds.
    var dwellMedianSec: Double
    /// Pauses of 10–60 s without any input during active work.
    var idleLapses: Int
    var idleLapseSeconds: Double
    /// Minutes of work since the last break of 5 min or more, at window end.
    var minutesSinceBreak: Double
    var keystrokes: Int
    /// Stretches of typing with >= 20 keys and no pause of 60 s or more.
    var typingSessions: Int
    var duringCall: Bool
    /// Median time from an app switch to the first key, click or scroll, seconds
    /// (needs 5 or more switches in the window).
    var resumeLatencyMedianSec: Double? = nil
    /// P90 / P50 of resume latencies: how heavy the slow tail is.
    var resumeLatencyTailRatio: Double? = nil
}

struct Gap: Codable, Sendable, Identifiable, Hashable {
    var id: UUID
    var start: Date
    var end: Date
    var reason: GapReason
}

/// Unit of transfer agent -> app.
struct WindowBatch: Codable, Sendable, Identifiable {
    var id: UUID
    var created: Date
    var keyboard: [KeyboardWindow]
    var pointer: [PointerWindow]
    var camera: [CameraWindow]
    var gaps: [Gap]
    var activity: [ContextWindow]? = nil   // work context; key avoids the word "text"
}

/// One camera sampling burst, produced by the Vision XPC service.
struct CameraSample: Codable, Sendable {
    var duration: TimeInterval
    var framesTotal: Int
    var framesWithFace: Int
    var framesLookAway: Int
    var lookAwayEpisodesSec: [Double]
    var headUnrestDeg: Double
    var blinks: Int
    var faceSeconds: Double
    var absentSeconds: Double? = nil
    var framesLookAwayPresent: Int? = nil
    var framesPresent: Int? = nil
    var faceSizeMedian: Double? = nil
    /// Absolute median angles in degrees (for preview and calibration).
    var yawMedianDeg: Double? = nil
    var pitchMedianDeg: Double? = nil
    /// Median pupil offsets (for calibration); nil if the eyes could not be read.
    var eyeXMedian: Double? = nil
    var eyeYMedian: Double? = nil
    /// Face frames measured with head and eyes. 0 = the whole sample is head-only.
    var framesWithEyes: Int? = nil
    var framesLookDown: Int? = nil
    var gazeSpreadDeg: Double? = nil
    var eyesClosedSeconds: Double? = nil
    /// Where most of the sample was spent (for the preview).
    var direction: GazeDirection? = nil
}

/// Settings the agent applies to the Vision service for one sample.
struct VisionConfig: Codable, Sendable {
    var calibration: GazeCalibration?
    /// Keep the camera running this long after the sample, so that a preview made of
    /// many short samples does not switch it on and off. It always stops by itself.
    var holdSeconds: Double = 0
    static let neutral = VisionConfig()
}

/// Answer of the Vision service: numbers, or the reason there are none.
struct CaptureReply: Codable, Sendable {
    var sample: CameraSample?
    var problem: CameraProblem?
}

// MARK: - Agent status

enum AgentState: String, Codable, Sendable {
    case recording
    case paused
    case gap
    case permissionMissing
}

struct AgentStatus: Codable, Sendable {
    var state: AgentState
    var gapReason: GapReason?
    var since: Date
    var pendingBatches: Int
    var inputPermission: Bool
    var cameraEnabled: Bool
    var cameraSampling: Bool
    var droppedEvents: Int

    // Companion (optional so an older agent build still decodes).
    var pausedUntil: Date? = nil
    var camera: CameraConfig? = nil
    var cameraPauseReason: CameraPauseReason? = nil
    var lastCameraMeasurement: CameraMeasurement? = nil
    var sensors: SensorSettings? = nil
    var devices: DeviceInfo? = nil
    var cameraProblem: CameraProblem? = nil
    /// Several samples in a row without a full measurement.
    var cameraTrouble: CameraTrouble? = nil
    var live: LiveWindow? = nil
    /// `Config.agentProtocolVersion` of the running agent; nil = older than this field.
    var protocolVersion: Int? = nil
}

/// How much the window being recorded right now holds. Counts only.
struct LiveWindow: Codable, Sendable, Hashable {
    var start: Date
    var keystrokes: Int
    var pointerMoves: Int
    var clicks: Int
    var appSwitches: Int
    var cameraSeconds: Double
}

// MARK: - Camera and sensor control (agent owns the state)

enum CameraMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case off
    case sampling
    case workBlocks

    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: "Off"
        case .sampling: "Sampling"
        case .workBlocks: "Work blocks only"
        }
    }
}

struct CameraSchedule: Codable, Sendable, Hashable {
    var enabled: Bool
    /// Calendar weekdays, 1 = Sunday … 7 = Saturday.
    var weekdays: Set<Int>
    var startHour: Int
    var endHour: Int

    static let workdays = CameraSchedule(enabled: false, weekdays: [2, 3, 4, 5, 6], startHour: 9, endHour: 18)

    func allows(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard enabled else { return true }
        let c = calendar.dateComponents([.weekday, .hour], from: date)
        guard let weekday = c.weekday, let hour = c.hour else { return true }
        return weekdays.contains(weekday) && hour >= startHour && hour < endHour
    }
}

struct CameraConfig: Codable, Sendable, Hashable {
    var mode: CameraMode
    var sampleSeconds: Double
    var periodSeconds: Double
    var schedule: CameraSchedule
    /// End of the current work block (mode `.workBlocks`).
    var workBlockUntil: Date?
    /// Where the screen is, seen from your seat; nil = typical values. The latest one;
    /// use `calibration(external:)` to get the one that fits the displays.
    var calibration: GazeCalibration?
    /// The one for the other display setup, so that docking does not undo it.
    var otherCalibration: GazeCalibration? = nil

    static let `default` = CameraConfig(
        mode: .off, sampleSeconds: 120, periodSeconds: 600,
        schedule: .workdays, workBlockUntil: nil, calibration: nil)

    var isOn: Bool { mode != .off }

    func calibration(external: Bool) -> GazeCalibration? {
        [calibration, otherCalibration].compactMap { $0 }.first { $0.externalDisplay == external }
    }

    /// Replaces the calibration of the same display setup and keeps the other one.
    mutating func setCalibration(_ new: GazeCalibration) {
        otherCalibration = calibration(external: !new.externalDisplay)
        calibration = new
    }

    mutating func removeCalibration(external: Bool) {
        calibration = calibration(external: !external)
        otherCalibration = nil
    }
}

enum CameraPauseReason: String, Codable, Sendable {
    case off, outsideSchedule, noWorkBlock, notCapturing, call, cameraBusy
    case externalDisplay, lowPower, lowBattery, hot, idle, preview

    var label: String {
        switch self {
        case .off: "Camera off"
        case .outsideSchedule: "outside the schedule"
        case .noWorkBlock: "no work block active"
        case .notCapturing: "capture paused or locked"
        case .call: "video call detected"
        case .cameraBusy: "camera in use by another app"
        case .externalDisplay: "external display, not calibrated yet"
        case .lowPower: "Low Power Mode"
        case .lowBattery: "battery under 20%"
        case .hot: "the Mac is too warm"
        case .idle: "no input in the last minute"
        case .preview: "preview running"
        }
    }

    /// You or your settings want it that way; whatever happened before does not matter now.
    var isIntended: Bool {
        switch self {
        case .off, .outsideSchedule, .noWorkBlock, .notCapturing: true
        default: false
        }
    }
}

struct CameraMeasurement: Codable, Sendable, Hashable {
    var time: Date
    var duration: TimeInterval
    var faceShare: Double
    /// Measured with head and eyes; false = head alone.
    var withEyes: Bool? = nil
}

struct SensorSettings: Codable, Sendable, Hashable {
    var keyboard: Bool
    var pointer: Bool
    var appSwitches: Bool
    static let all = SensorSettings(keyboard: true, pointer: true, appSwitches: true)
}

struct DeviceInfo: Codable, Sendable, Hashable {
    var keyboard: DeviceClass
    var pointer: DeviceClass
    var externalDisplay: Bool
    /// False if IOHIDManager could not be opened: devices are then "unknown".
    var perEventAttribution: Bool
}

/// Derived live values for camera setup. Never an image.
struct CameraPreview: Codable, Sendable, Hashable {
    var faceFound = false
    var yawDeg: Double?
    var pitchDeg: Double?
    /// Pupil offsets; nil if the eyes could not be read.
    var eyeX: Double?
    var eyeY: Double?
    var direction: GazeDirection?
    var faceSize: Double?
    var problem: CameraProblem?
    /// The agent refused: camera off, capture paused, call running …
    var pauseReason: CameraPauseReason?

    var eyesFound: Bool { eyeX != nil }

    var reading: CalibrationReading? {
        guard faceFound, let yawDeg, let pitchDeg else { return nil }
        return CalibrationReading(yaw: yawDeg, pitch: pitchDeg, eyeX: eyeX, eyeY: eyeY)
    }
}

// MARK: - Context entered in the main app

enum EventKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case starter
    case waningFelt
    case noStarter
    case caffeine
    case sleep
    case exercise
    case alcohol
    case meal
    case meeting
    case stress
    case illness
    case custom

    /// Entries saved by early versions use other words for the first two kinds.
    private static let formerNames: [String: EventKind] = ["intake": .starter, "noMedication": .noStarter]

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let kind = EventKind(rawValue: raw) ?? Self.formerNames[raw] else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown event kind")
        }
        self = kind
    }

    var id: String { rawValue }

    var label: String {
        switch self {
        case .starter: "Starter"
        case .waningFelt: "Feeling it fade"
        case .noStarter: "No starter today"
        case .caffeine: "Caffeine"
        case .sleep: "Sleep"
        case .exercise: "Exercise"
        case .alcohol: "Alcohol (night before)"
        case .meal: "Meal"
        case .meeting: "Meetings"
        case .stress: "Stress"
        case .illness: "Illness"
        case .custom: "Custom event"
        }
    }

    var symbol: String {
        switch self {
        case .starter: "sunrise"
        case .waningFelt: "arrow.down.right.circle"
        case .noStarter: "circle.slash"
        case .caffeine: "cup.and.saucer"
        case .sleep: "bed.double"
        case .exercise: "figure.run"
        case .alcohol: "wineglass"
        case .meal: "fork.knife"
        case .meeting: "person.3"
        case .stress: "bolt.heart"
        case .illness: "thermometer.medium"
        case .custom: "tag"
        }
    }

    /// Unit of the optional quantity; nil = no quantity. Starters bring their own.
    var unit: String? {
        switch self {
        case .starter: StarterUnit.standard
        case .caffeine: "mg"
        case .sleep: "h"
        case .exercise: "min"
        case .alcohol: "drinks"
        case .meeting: "h"
        case .stress, .illness: "1–5"
        case .waningFelt, .noStarter, .meal, .custom: nil
        }
    }

    var defaultQuantity: Double? {
        switch self {
        case .caffeine: 80
        case .sleep: 7
        case .exercise: 30
        case .alcohol: 1
        case .meeting: 1
        case .stress, .illness: 3
        default: nil
        }
    }

    /// Kinds offered for quick entry (starter has its own button).
    static let quickKinds: [EventKind] = [.caffeine, .sleep, .exercise, .meal, .meeting, .stress, .alcohol, .illness, .noStarter, .custom]
}

/// Generic logged event: starter, "feeling it fade", caffeine, sleep, …
struct LogEvent: Codable, Sendable, Identifiable, Hashable {
    var id: UUID
    var time: Date
    var kind: EventKind
    var quantity: Double?
    /// What the starter was, for `.starter`.
    var name: String?
    /// Unit of the starter's amount; nil = mg.
    var amountUnit: String?
    var label: String?
    var note: String?

    var unit: String? { kind == .starter ? (amountUnit ?? StarterUnit.standard) : kind.unit }

    var asStarter: Starter? {
        guard kind == .starter else { return nil }
        return Starter(id: id, time: time, name: name ?? "", amount: quantity ?? 0,
                       unit: amountUnit ?? StarterUnit.standard)
    }

    var title: String {
        switch kind {
        case .starter:
            return asStarter?.label ?? kind.label
        case .custom:
            return label?.isEmpty == false ? label! : kind.label
        default:
            guard let quantity, let unit else { return kind.label }
            return "\(kind.label) \(quantity.formatted()) \(unit)"
        }
    }

    init(id: UUID = UUID(), time: Date, kind: EventKind, quantity: Double? = nil,
         name: String? = nil, amountUnit: String? = nil, label: String? = nil, note: String? = nil) {
        self.id = id
        self.time = time
        self.kind = kind
        self.quantity = quantity
        self.name = name
        self.amountUnit = amountUnit
        self.label = label
        self.note = note
    }

    private enum FormerKeys: String, CodingKey { case preparation }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let former = try decoder.container(keyedBy: FormerKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  time: try c.decode(Date.self, forKey: .time),
                  kind: try c.decode(EventKind.self, forKey: .kind),
                  quantity: try c.decodeIfPresent(Double.self, forKey: .quantity),
                  name: try c.decodeIfPresent(String.self, forKey: .name)
                      ?? former.decodeIfPresent(String.self, forKey: .preparation),
                  amountUnit: try c.decodeIfPresent(String.self, forKey: .amountUnit),
                  label: try c.decodeIfPresent(String.self, forKey: .label),
                  note: try c.decodeIfPresent(String.self, forKey: .note))
    }
}

struct SelfReport: Codable, Sendable, Identifiable, Hashable {
    var id: UUID
    var time: Date
    var focus: Int                    // 1...5
    var note: String?
    var restlessness: Int? = nil      // 1...5
    var mood: Int? = nil              // 1...5
}

struct ReactionTestResult: Codable, Sendable, Identifiable, Hashable {
    var id: UUID
    var time: Date
    var trials: Int
    var medianMs: Double
    var spreadMs: Double
    var outlierShare: Double

    // PVT (optional; older short tests do not have them).
    /// Responses slower than 500 ms.
    var lapses: Int? = nil
    /// Mean of the slowest 10 % of responses, ms.
    var slowest10Ms: Double? = nil
    var falseStarts: Int? = nil
    var durationSec: Double? = nil
    var meanReciprocal: Double? = nil   // mean of 1000/RT, the standard PVT speed measure

    var isPVT: Bool { durationSec != nil }
}
