import Foundation

enum FeatureSource: String, Codable, Sendable, CaseIterable {
    case keyboard, pointer, camera, context

    var label: String {
        switch self {
        case .keyboard: "Keyboard"
        case .pointer: "Pointer"
        case .camera: "Camera"
        case .context: "Work context"
        }
    }
}

/// Normalisation group: each metric is compared only with itself on the same
/// device class and in the same program category.
struct FeatureGroup: Hashable, Codable, Sendable {
    var source: FeatureSource
    var device: DeviceClass?
    var app: AppCategory?
    /// How it was measured, where that changes the values (camera with or without eyes).
    var variant: String?

    var key: String {
        "\(source.rawValue)/\(device.map { String($0.rawValue) } ?? "-")/\(app.map { String($0.rawValue) } ?? "-")"
            + (variant.map { "/\($0)" } ?? "")
    }
}

struct FeatureRow: Sendable {
    var time: Date              // window midpoint
    var group: FeatureGroup
    var values: [String: Double]
    /// How much input is behind the row. Within one slot, 900 keystrokes in one app
    /// say more than 30 in another. Only compared among rows of the same source.
    var evidence = 1.0
}

/// What a signal is about. Many signals measure nearly the same thing (five of them
/// typing rhythm), so Drift averages within a family first and then across families.
/// That way corrections and the touchpad each have a voice as loud as rhythm.
enum FeatureFamily: String, Sendable, CaseIterable, Codable {
    case rhythm, pauses, corrections, aim, unrest, switching, attention

    var label: String {
        switch self {
        case .rhythm: "Typing rhythm"
        case .pauses: "Typing pauses"
        case .corrections: "Corrections"
        case .aim: "Pointer aim"
        case .unrest: "Pointer unrest"
        case .switching: "Switching"
        case .attention: "Looking away"
        }
    }
}

// MARK: - Catalog

/// Which direction of a deviation counts as "drifting".
enum FeatureDirection: String, Sendable {
    case higherIsWorse
    case lowerIsWorse
    case either
}

/// What a feature is used for.
enum FeatureRole: String, Sendable {
    /// Counts towards Drift.
    case index
    /// Speed of typing or pointing: shown separately, not part of Drift
    /// (faster is not steadier).
    case tempo
    /// Explanatory factor (e.g. work time since a break), never part of Drift.
    case covariate
}

struct FeatureInfo: Sendable, Identifiable {
    var key: String
    var source: FeatureSource
    var label: String
    var unit: String
    var explanation: String
    var direction: FeatureDirection
    var role: FeatureRole
    var id: String { key }
}

enum FeatureCatalog {
    static let all: [FeatureInfo] = [
        // Keyboard
        .init(key: "kb.ikiCV", source: .keyboard, label: "Typing rhythm spread", unit: "",
              explanation: "How even the gaps between keystrokes are within a burst of typing. The typing counterpart of an uneven reaction time.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.ikiTail", source: .keyboard, label: "Slow keystrokes", unit: "×",
              explanation: "The slowest 10 % of keystroke gaps compared with the median. A high value means many small hesitations.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.ikiMAD", source: .keyboard, label: "Keystroke spread (MAD)", unit: "ms",
              explanation: "A robust measure of how much the gaps vary within a burst of typing.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.preWordPause", source: .keyboard, label: "Pause before a word", unit: "ms",
              explanation: "Time from the space bar to the next letter: planning and finding the word.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.pauseIQR", source: .keyboard, label: "Pause spread", unit: "ms",
              explanation: "The distance between short and long pauses (interquartile range).",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.pauseP90", source: .keyboard, label: "Long pauses (P90)", unit: "ms",
              explanation: "The longest 10 % of pauses under a minute.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.longPauseShare", source: .keyboard, label: "Share of pauses ≥ 2 s", unit: "%",
              explanation: "How often typing stops for at least 2 seconds.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.deleteRate", source: .keyboard, label: "Delete rate", unit: "%",
              explanation: "Share of keystrokes that are deletes.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.correctionLoad", source: .keyboard, label: "Taking back", unit: "%",
              explanation: "Share of typing spent on taking something back: deletes, a held delete key and undo together.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.correctionDepth", source: .keyboard, label: "Correction depth", unit: "keys",
              explanation: "Average length of a run of deletes: a quick typo fix or starting the sentence again.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.longCorrections", source: .keyboard, label: "Long corrections", unit: "%",
              explanation: "Share of corrections that remove 5 characters or more.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.restarts", source: .keyboard, label: "Restarts", unit: "/100 keys",
              explanation: "Deleting again within 8 keys of the last correction: write, delete, write, delete.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.undoRate", source: .keyboard, label: "Undo", unit: "/100 keys",
              explanation: "How often you press Command-Z.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.correctionPause", source: .keyboard, label: "Pause after a correction", unit: "ms",
              explanation: "Time from the last delete to the next letter: finding the thread again.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.burstLength", source: .keyboard, label: "Burst length", unit: "keys",
              explanation: "Keystrokes between two pauses of 2 s or more.",
              direction: .lowerIsWorse, role: .index),
        .init(key: "kb.holdSpread", source: .keyboard, label: "Key hold spread", unit: "ms",
              explanation: "How much the time a letter key stays down varies.",
              direction: .higherIsWorse, role: .index),
        .init(key: "kb.ikiMedian", source: .keyboard, label: "Typing tempo (keystroke gap)", unit: "ms",
              explanation: "The typical gap between keystrokes in a burst. Tempo is kept out of Drift.",
              direction: .either, role: .tempo),
        .init(key: "kb.intraWordPause", source: .keyboard, label: "Gap within a word", unit: "ms",
              explanation: "Motor rhythm between two letters. Tempo is kept out of Drift.",
              direction: .either, role: .tempo),
        .init(key: "kb.holdMedian", source: .keyboard, label: "Key hold time", unit: "ms",
              explanation: "How long a letter key typically stays down. Tempo is kept out of Drift.",
              direction: .either, role: .tempo),
        .init(key: "kb.pauseMedian", source: .keyboard, label: "Median pause", unit: "ms",
              explanation: "The typical pause between keystrokes, short hesitations included. Tempo is kept out of Drift.",
              direction: .either, role: .tempo),

        // Pointer
        .init(key: "pt.efficiency", source: .pointer, label: "Pointer accuracy", unit: "",
              explanation: "Straight distance divided by the path actually travelled before a click. 1 is perfectly straight.",
              direction: .lowerIsWorse, role: .index),
        .init(key: "pt.overshoot", source: .pointer, label: "Overshoot", unit: "%",
              explanation: "Share of clicks where the pointer first went past the target.",
              direction: .higherIsWorse, role: .index),
        .init(key: "pt.submovements", source: .pointer, label: "Corrections", unit: "",
              explanation: "Number of corrective movements while approaching a target.",
              direction: .higherIsWorse, role: .index),
        .init(key: "pt.braking", source: .pointer, label: "Braking phase", unit: "%",
              explanation: "Share of the approach time spent in the last 10 % of the distance.",
              direction: .higherIsWorse, role: .index),
        .init(key: "pt.restJitter", source: .pointer, label: "Pointer rest", unit: "px",
              explanation: "Small movements just before a click, while the pointer is meant to be still.",
              direction: .higherIsWorse, role: .index),
        .init(key: "pt.directionChanges", source: .pointer, label: "Direction changes", unit: "/1000 px",
              explanation: "How often the pointer reverses direction.",
              direction: .higherIsWorse, role: .index),
        .init(key: "pt.aimless", source: .pointer, label: "Movement without a goal", unit: "%",
              explanation: "Share of touchpad or mouse movements that end in neither a click nor a scroll.",
              direction: .higherIsWorse, role: .index),
        .init(key: "pt.hesitations", source: .pointer, label: "Stops on the way", unit: "/1000 px",
              explanation: "Short stops of 0.1 to 0.5 s in the middle of a movement.",
              direction: .higherIsWorse, role: .index),
        .init(key: "pt.paceSpread", source: .pointer, label: "Uneven pace", unit: "",
              explanation: "How much the speed differs from one movement to the next. The pointer's counterpart of typing rhythm.",
              direction: .higherIsWorse, role: .index),
        .init(key: "pt.misclickRate", source: .pointer, label: "Misclicks", unit: "%",
              explanation: "Quick corrective clicks after a small movement.",
              direction: .higherIsWorse, role: .index),
        .init(key: "pt.scrollReversals", source: .pointer, label: "Scroll reversals", unit: "/100",
              explanation: "Scrolling back and forth: searching and re-reading.",
              direction: .higherIsWorse, role: .index),
        .init(key: "pt.scrollShare", source: .pointer, label: "Scroll share", unit: "%",
              explanation: "Share of scrolling in all pointer activity. The page coasting on after a flick does not count.",
              direction: .either, role: .index),
        .init(key: "pt.speed", source: .pointer, label: "Pointer tempo", unit: "px/s",
              explanation: "Speed while moving. Tempo is kept out of Drift.",
              direction: .either, role: .tempo),

        // Camera
        .init(key: "cam.lookAwayShare", source: .camera, label: "Looking away (share)", unit: "%",
              explanation: "Share of the time at the desk with your head or eyes turned away from the screen.",
              direction: .higherIsWorse, role: .index),
        .init(key: "cam.lookAwayRate", source: .camera, label: "Looking away per minute", unit: "/min",
              explanation: "How often you look away from the screen.",
              direction: .higherIsWorse, role: .index),
        .init(key: "cam.lookAwayDuration", source: .camera, label: "Length of a look away", unit: "s",
              explanation: "Average length of a look away.",
              direction: .higherIsWorse, role: .index),
        .init(key: "cam.returnTime", source: .camera, label: "Return time", unit: "s",
              explanation: "Median over looks away longer than 1 s: how quickly you turn back.",
              direction: .higherIsWorse, role: .index),
        .init(key: "cam.lookDown", source: .camera, label: "Looking down", unit: "%",
              explanation: "Share of the time at the desk spent looking below the screen for 1.5 s or longer: phone, notes, hands.",
              direction: .higherIsWorse, role: .index),
        .init(key: "cam.gazeSpread", source: .camera, label: "Eye movement on the screen", unit: "°",
              explanation: "How far your eyes wander while they are on the screen. Never where they are.",
              direction: .either, role: .index),
        .init(key: "cam.eyesClosed", source: .camera, label: "Eyes closed", unit: "%",
              explanation: "Share of the time at the desk with the eyes closed for more than half a second.",
              direction: .higherIsWorse, role: .index),
        .init(key: "cam.headUnrest", source: .camera, label: "Head movement", unit: "°",
              explanation: "Spread of the head angles.",
              direction: .higherIsWorse, role: .index),
        .init(key: "cam.blinkRate", source: .camera, label: "Blinks", unit: "/min",
              explanation: "Blinks per minute while a face is in view.",
              direction: .either, role: .index),
        .init(key: "cam.absence", source: .camera, label: "Away from the desk", unit: "%",
              explanation: "Share of measured time with no face for 5 s or longer. Kept out of Drift.",
              direction: .either, role: .covariate),
        .init(key: "cam.faceSize", source: .camera, label: "Distance to the screen", unit: "",
              explanation: "Face width in the image: larger means closer. Posture, kept out of Drift.",
              direction: .either, role: .covariate),
        .init(key: "cam.lean", source: .camera, label: "Leaning in", unit: "°",
              explanation: "Head tilt relative to your calibrated sitting position.",
              direction: .either, role: .covariate),

        // Work context
        .init(key: "ctx.appSwitchRate", source: .context, label: "App switches", unit: "/h",
              explanation: "How often per hour the front app changes: jumping between tasks.",
              direction: .higherIsWorse, role: .index),
        .init(key: "ctx.dwell", source: .context, label: "Time in one app", unit: "s",
              explanation: "Median time in one app before switching.",
              direction: .lowerIsWorse, role: .index),
        .init(key: "ctx.idleLapseRate", source: .context, label: "Idle lapses", unit: "/h",
              explanation: "Pauses of 10–60 s with no input at all in the middle of active work.",
              direction: .higherIsWorse, role: .index),
        .init(key: "ctx.resumeTail", source: .context, label: "Slow restarts", unit: "×",
              explanation: "After switching apps, how much longer the slowest restarts take than the usual one. The everyday cousin of an uneven reaction time.",
              direction: .higherIsWorse, role: .index),
        .init(key: "ctx.resumeLatency", source: .context, label: "Restart time", unit: "s",
              explanation: "Median time from switching apps to the first key, click or scroll. Tempo, kept out of Drift.",
              direction: .either, role: .tempo),
        .init(key: "ctx.minutesSinceBreak", source: .context, label: "Work time since break", unit: "min",
              explanation: "Minutes since the last break of 5 min or more. A background factor, kept out of Drift.",
              direction: .either, role: .covariate),
        .init(key: "ctx.typingVolume", source: .context, label: "Typing volume", unit: "keys/h",
              explanation: "Keystrokes per active hour. Kept out of Drift.",
              direction: .either, role: .covariate),
        .init(key: "ctx.typingSessions", source: .context, label: "Typing sessions", unit: "/h",
              explanation: "Stretches of typing with at least 20 keystrokes, per hour. Kept out of Drift.",
              direction: .either, role: .covariate),
    ]

    /// Raised when a feature changes its meaning; an older baseline is rebuilt then.
    static let version = 2

    static func family(_ key: String) -> FeatureFamily? { families[key] }

    private static let families: [String: FeatureFamily] = {
        let members: [FeatureFamily: [String]] = [
            .rhythm: ["kb.ikiCV", "kb.ikiTail", "kb.ikiMAD", "kb.preWordPause", "kb.holdSpread"],
            .pauses: ["kb.pauseIQR", "kb.pauseP90", "kb.longPauseShare", "kb.burstLength"],
            .corrections: ["kb.correctionLoad", "kb.deleteRate", "kb.correctionDepth", "kb.longCorrections",
                           "kb.restarts", "kb.undoRate", "kb.correctionPause"],
            .aim: ["pt.efficiency", "pt.overshoot", "pt.submovements", "pt.braking", "pt.misclickRate"],
            .unrest: ["pt.restJitter", "pt.directionChanges", "pt.hesitations", "pt.aimless", "pt.paceSpread",
                      "pt.scrollReversals", "pt.scrollShare"],
            .switching: ["ctx.appSwitchRate", "ctx.dwell", "ctx.idleLapseRate", "ctx.resumeTail"],
            .attention: ["cam.lookAwayShare", "cam.lookAwayRate", "cam.lookAwayDuration", "cam.returnTime",
                         "cam.lookDown", "cam.gazeSpread", "cam.headUnrest", "cam.blinkRate", "cam.eyesClosed"],
        ]
        return Dictionary(uniqueKeysWithValues: members.flatMap { family, keys in keys.map { ($0, family) } })
    }()

    static let byKey: [String: FeatureInfo] = Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0) })

    static func info(_ key: String) -> FeatureInfo? { byKey[key] }
}

// MARK: - Extraction

enum FeatureExtractor {
    /// Camera windows with less coverage than this are skipped.
    static let minimumCameraCoverage = 0.1
    /// Context windows with less activity than this say nothing about rates.
    static let minimumActiveMinutes = 3.0

    /// Windows during calls are excluded: talking instead of typing distorts the patterns.
    static func rows(keyboard: [KeyboardWindow], pointer: [PointerWindow], camera: [CameraWindow],
                     context: [ContextWindow] = []) -> [FeatureRow] {
        var rows: [FeatureRow] = []

        for w in keyboard where !w.duringCall {
            var values: [String: Double?] = [
                "kb.holdMedian": w.holdMedianMs,
                "kb.holdSpread": w.holdSpreadMs,
                "kb.pauseMedian": w.pauseP50Ms,
                "kb.pauseIQR": w.pauseP75Ms - w.pauseP25Ms,
                "kb.pauseP90": w.pauseP90Ms,
                "kb.longPauseShare": w.longPauseShare,
                "kb.deleteRate": w.deleteRate,
                "kb.burstLength": w.meanBurstLength,
            ]
            values["kb.ikiMedian"] = w.ikiMedianMs
            values["kb.ikiMAD"] = w.ikiMadMs
            values["kb.ikiCV"] = w.ikiCV
            values["kb.ikiTail"] = w.ikiTailRatio
            values["kb.preWordPause"] = w.preWordPauseMs
            values["kb.intraWordPause"] = w.intraWordPauseMs
            // Older windows missed held deletes, so their run lengths are not comparable.
            if (w.metrics ?? 1) >= 2 {
                values["kb.correctionDepth"] = w.correctionDepth
                values["kb.longCorrections"] = w.longCorrectionShare
                values["kb.correctionLoad"] = w.correctionLoad
                values["kb.restarts"] = w.restartRate
                values["kb.undoRate"] = w.undoRate
                values["kb.correctionPause"] = w.correctionPauseMs
            }
            rows.append(FeatureRow(
                time: w.start.addingTimeInterval(w.duration / 2),
                group: FeatureGroup(source: .keyboard, device: w.device, app: w.appCategory),
                values: finite(values), evidence: Double(max(1, w.keystrokes))))
        }

        for w in pointer where !w.duringCall {
            var values: [String: Double?] = [
                "pt.speed": w.speedPxPerSec,
                "pt.efficiency": w.pathEfficiency,
                "pt.directionChanges": w.directionChangesPer1000Px,
                "pt.misclickRate": w.clicks > 0 ? Double(w.misclicks) / Double(w.clicks) : nil,
            ]
            // Older windows counted the page coasting on after a flick as scrolling.
            if (w.metrics ?? 1) >= 2 {
                values["pt.scrollShare"] = w.scrollShare
                values["pt.scrollReversals"] = w.scrollReversalRate
                values["pt.aimless"] = w.aimlessShare
                values["pt.hesitations"] = w.hesitationsPer1000Px
                values["pt.paceSpread"] = w.paceCV
            }
            values["pt.overshoot"] = w.overshootShare
            values["pt.submovements"] = w.submovementsMedian
            values["pt.braking"] = w.brakingShare
            values["pt.restJitter"] = w.restJitterPx
            rows.append(FeatureRow(
                time: w.start.addingTimeInterval(w.duration / 2),
                group: FeatureGroup(source: .pointer, device: w.device, app: w.appCategory),
                values: finite(values), evidence: Double(max(1, w.moveEvents))))
        }

        for w in camera where w.coverage >= minimumCameraCoverage {
            let measuredMinutes = w.duration * w.coverage / 60
            var values: [String: Double?] = [
                "cam.lookAwayShare": w.presentLookAwayShare ?? w.lookAwayShare,
                "cam.lookAwayRate": measuredMinutes > 0 ? Double(w.lookAwayCount) / measuredMinutes : nil,
                "cam.lookAwayDuration": w.lookAwayMeanDurationSec,
                "cam.returnTime": w.returnTimeMedianSec,
                "cam.headUnrest": w.headUnrestDeg,
                "cam.blinkRate": w.blinkRatePerMin,
            ]
            values["cam.absence"] = w.absenceShare ?? w.noFaceShare
            values["cam.faceSize"] = w.faceSizeMedian
            values["cam.lean"] = w.relativePitchDeg
            values["cam.lookDown"] = w.lookDownShare
            values["cam.gazeSpread"] = w.gazeSpreadDeg
            values["cam.eyesClosed"] = w.eyesClosedShare
            // With eyes, many more looks away are seen than with the head alone:
            // two different yardsticks, so two groups.
            let withEyes = (w.eyesUsedShare ?? 0) >= 0.5
            rows.append(FeatureRow(
                time: w.start.addingTimeInterval(w.duration / 2),
                group: FeatureGroup(source: .camera, device: nil, app: nil, variant: withEyes ? "eyes" : nil),
                values: finite(values)))
        }

        for w in context where !w.duringCall {
            let activeHours = w.activeSeconds / 3600
            guard w.activeSeconds / 60 >= minimumActiveMinutes else { continue }
            var values: [String: Double?] = [
                "ctx.appSwitchRate": Double(w.appSwitches) / activeHours,
                "ctx.dwell": w.dwellMedianSec,
                "ctx.idleLapseRate": Double(w.idleLapses) / activeHours,
                "ctx.minutesSinceBreak": w.minutesSinceBreak,
                "ctx.typingVolume": Double(w.keystrokes) / activeHours,
                "ctx.typingSessions": Double(w.typingSessions) / activeHours,
            ]
            values["ctx.resumeLatency"] = w.resumeLatencyMedianSec
            values["ctx.resumeTail"] = w.resumeLatencyTailRatio
            rows.append(FeatureRow(
                time: w.start.addingTimeInterval(w.duration / 2),
                group: FeatureGroup(source: .context, device: nil, app: nil),
                values: finite(values)))
        }

        return rows.sorted { $0.time < $1.time }
    }

    private static func finite(_ values: [String: Double?]) -> [String: Double] {
        var result: [String: Double] = [:]
        for (key, value) in values {
            if let value, value.isFinite { result[key] = value }
        }
        return result
    }
}

enum StarterTiming {
    /// Hours since the most recent starter at or before `time`, if within `maxHours`.
    static func hoursSinceStarter(at time: Date, starters sortedStarters: [Starter], maxHours: Double = 16) -> Double? {
        guard let last = sortedStarters.last(where: { $0.time <= time }) else { return nil }
        let hours = time.timeIntervalSince(last.time) / 3600
        return hours <= maxHours ? hours : nil
    }
}
