import Foundation

/// A synthetic person with a known ground truth. Used to check that the
/// estimators recover what was put in (tests), and to fill demo mode
/// (`Takt --demo`) so screenshots never contain real data.
struct SimulatedPerson: Sendable {
    var days = 28
    /// Usual starter time, clock hours (8.0 = 08:00).
    var starterHour = 8.0
    /// Day-to-day spread of the starter time, hours (SD). 0 = always at the same minute.
    var starterJitterHours = 0.75
    /// Ground truth: hours after the starter when typing settles and when it fades.
    var steadyOnsetHours = 1.0
    var steadyEndHours = 5.5
    /// Day-to-day spread of the steady window's end, hours (SD). Used by demo mode.
    var steadyEndJitterHours = 0.0
    /// Adversarial case: drift depends only on the clock (rises at `clockRiseHour`),
    /// not on the starter. Estimators must not report a steady window then.
    var timeOfDayOnly = false
    var clockRiseHour = 14.0
    /// Every n-th weekday is logged as "No starter today" (0 = never).
    var noStarterEvery = 9
    /// Noise of the index-level simulation (Drift units, SD).
    var indexNoise = 0.12
    /// Multiplicative noise of window features (SD of the log factor).
    var featureNoise = 0.08
    var seed: UInt64 = 42
    /// Last simulated day ends here (demo: today).
    var end = Date()
}

/// Everything the database would hold after `days` of use.
struct SimulatedDataset: Sendable {
    var keyboard: [KeyboardWindow] = []
    var pointer: [PointerWindow] = []
    var context: [ContextWindow] = []
    var camera: [CameraWindow] = []
    var gaps: [Gap] = []
    var events: [LogEvent] = []
    var selfReports: [SelfReport] = []
    var reactionTests: [ReactionTestResult] = []
}

enum Simulator {
    static let windowMinutes = 15.0
    static let workStartHour = 8.5
    static let workEndHour = 18.5
    static let lunch = 12.5..<13.25

    /// The demo person changes how they start the day. The ground truth does not
    /// change with it, so "no clear difference" is the right answer.
    static let earlierRoutine = [StarterPreset(name: "Caffeine", amount: 80)]
    static let laterRoutine = [StarterPreset(name: "Caffeine", amount: 80),
                               StarterPreset(name: "L-theanine", amount: 200)]
    /// Longer ago than the baseline lookback, so the beat is already found again.
    static let laterRoutineDays = 15
    static let cameraDays = 14

    // MARK: Ground truth

    /// Latent drift at a moment, 0 = fully steady, ~1.2 = clearly drifting.
    static func latentDrift(_ person: SimulatedPerson, hoursSinceStarter: Double?, clockHour: Double) -> Double {
        let evening = max(0, clockHour - 17) * 0.08
        if person.timeOfDayOnly {
            let rise = clockHour - person.clockRiseHour
            let base = rise < 0 ? 0.1 : min(1.2, 0.1 + rise * 2.2)
            return base + evening
        }
        guard let h = hoursSinceStarter, h >= 0 else { return 1.1 + evening }
        let onset = person.steadyOnsetHours
        let end = person.steadyEndHours
        let drift: Double
        if h < onset {
            drift = 1.0 - 0.9 * (h / onset)
        } else if h < end {
            drift = 0.1
        } else if h < end + 0.5 {
            drift = 0.1 + 1.1 * ((h - end) / 0.5)
        } else {
            drift = min(1.6, 1.2 + 0.1 * (h - end - 0.5))
        }
        return drift + evening
    }

    // MARK: Index level (for estimator tests)

    /// Days of Drift points straight from the ground truth: on beat ≈ 0.4, drifting
    /// ≈ 1.7, with `normalUpper` = 1.0 as the on-beat edge.
    static func indexDays(_ person: SimulatedPerson, calendar: Calendar = .current) -> [DayRecord] {
        var rng = SeededGenerator(seed: person.seed)
        let lastDay = calendar.startOfDay(for: person.end)
        return (0..<person.days).map { offset -> DayRecord in
            let day = calendar.date(byAdding: .day, value: offset - person.days + 1, to: lastDay)!
            let starterHour = person.starterHour + person.starterJitterHours * gaussian(&rng)
            let starter = Starter(id: UUID(), time: day.addingTimeInterval(starterHour * 3600), name: "Sim", amount: 1)
            var points: [IndexPoint] = []
            var clock = workStartHour
            while clock < workEndHour {
                let t = day.addingTimeInterval(clock * 3600)
                let since = t.timeIntervalSince(starter.time) / 3600
                let d = latentDrift(person, hoursSinceStarter: since, clockHour: clock)
                points.append(IndexPoint(time: t, value: max(0, 0.3 + 1.2 * d + person.indexNoise * gaussian(&rng)),
                                         sources: 2))
                clock += windowMinutes / 60
            }
            return DayRecord(day: day, points: points, starters: [starter], noStarter: false, sleepHours: 7,
                             caffeineMg: 0, afternoonCaffeine: false, waningFeltHours: nil, cameraUsed: false,
                             focusMean: nil, pvtLapses: nil, pvtMedianMs: nil,
                             weekday: calendar.component(.weekday, from: day))
        }
    }

    // MARK: Window level (for demo mode)

    /// Raw windows and entries, as the agent and the menu bar would have produced them.
    static func dataset(_ person: SimulatedPerson, calendar: Calendar = .current) -> SimulatedDataset {
        var rng = SeededGenerator(seed: person.seed)
        // Its own sequence, so that signals added later do not change the numbers above.
        var extra = SeededGenerator(seed: person.seed &+ 1)
        var out = SimulatedDataset()
        let lastDay = calendar.startOfDay(for: person.end)
        var weekdayIndex = 0

        for offset in 0..<person.days {
            let day = calendar.date(byAdding: .day, value: offset - person.days + 1, to: lastDay)!
            let weekday = calendar.component(.weekday, from: day)
            let weekend = weekday == 1 || weekday == 7
            var person = person
            if person.steadyEndJitterHours > 0 {
                person.steadyEndHours += person.steadyEndJitterHours * gaussian(&rng)
            }
            func at(_ hour: Double) -> Date { day.addingTimeInterval(hour * 3600) }

            // Morning: sleep, starter (or not). Some days, an afternoon coffee.
            let sleep = (7.0 + 0.9 * gaussian(&rng)).clamped(4.5, 9.5).rounded(toNearest: 0.25)
            out.events.append(LogEvent(time: at(7.2), kind: .sleep, quantity: sleep))
            var starterTime: Date?
            if !weekend {
                weekdayIndex += 1
                if person.noStarterEvery > 0, weekdayIndex % person.noStarterEvery == 0 {
                    out.events.append(LogEvent(time: at(8.0), kind: .noStarter))
                } else {
                    let hour = person.starterHour + person.starterJitterHours * gaussian(&rng)
                    starterTime = at(hour)
                    let routine = offset < person.days - laterRoutineDays ? earlierRoutine : laterRoutine
                    for s in routine {
                        out.events.append(LogEvent(time: at(hour), kind: .starter, quantity: s.amount,
                                                   name: s.name, amountUnit: s.unit))
                    }
                }
            }
            if uniform(&rng) < 0.3 { out.events.append(LogEvent(time: at(15.0), kind: .caffeine, quantity: 80)) }

            let shortNight = sleep < 6 ? 0.25 : 0
            func drift(_ hour: Double) -> Double {
                let since = starterTime.map { at(hour).timeIntervalSince($0) / 3600 }
                return latentDrift(person, hoursSinceStarter: since, clockHour: hour) + shortNight
            }

            // Work windows. Weekends: a short session only.
            let start = weekend ? 10.5 : workStartHour
            let stop = weekend ? 13.0 : workEndHour
            var hour = start
            var sinceBreak = 0.0
            while hour < stop {
                if lunch.contains(hour), !weekend {
                    hour += windowMinutes / 60
                    sinceBreak = 0
                    continue
                }
                let d = drift(hour + windowMinutes / 120)
                let windowStart = at(hour)
                let app: AppCategory = [.writing, .coding, .browser, .communication][Int(uniform(&rng) * 4) % 4]
                var keyboard = keyboardWindow(start: windowStart, app: app, drift: d, person, &rng)
                var pointer = pointerWindow(start: windowStart, app: app, drift: d, person, &rng)
                addCorrections(to: &keyboard, drift: d, person, &extra)
                addMovement(to: &pointer, drift: d, person, &extra)
                out.keyboard.append(keyboard)
                out.pointer.append(pointer)
                // The camera is switched on for the last two weeks, in most work windows.
                if !weekend, offset >= person.days - cameraDays, uniform(&extra) < 0.8 {
                    out.camera.append(cameraWindow(start: windowStart, drift: d, person, &extra))
                }
                sinceBreak += windowMinutes
                out.context.append(contextWindow(start: windowStart, drift: d, minutesSinceBreak: sinceBreak,
                                                 person, &rng))
                hour += windowMinutes / 60
            }
            if !weekend {
                out.gaps.append(Gap(id: UUID(), start: at(lunch.lowerBound), end: at(lunch.upperBound),
                                    reason: .screenLocked))
                if uniform(&rng) < 0.25 {
                    let g = 10 + uniform(&rng) * 6
                    out.gaps.append(Gap(id: UUID(), start: at(g), end: at(g + 0.1), reason: .secureInput))
                }
            }

            // "Feeling it fade", a bit before the measured end on most days.
            if let starterTime, !person.timeOfDayOnly, uniform(&rng) < 0.65 {
                let felt = person.steadyEndHours - 0.3 + 0.4 * gaussian(&rng)
                out.events.append(LogEvent(time: starterTime.addingTimeInterval(felt * 3600), kind: .waningFelt))
            }

            // Check-ins at the usual reminder hours.
            for h in [10.0, 13.0, 16.0] where h < stop {
                let d = drift(h)
                let focus = Int((4.6 - 1.8 * d + 0.5 * gaussian(&rng)).rounded()).clamped(1, 5)
                let restless = Int((1.8 + 1.2 * d + 0.6 * gaussian(&rng)).rounded()).clamped(1, 5)
                out.selfReports.append(SelfReport(id: UUID(), time: at(h + 0.05), focus: focus,
                                                  note: nil, restlessness: restless,
                                                  mood: Int((3.5 + 0.6 * gaussian(&rng)).rounded()).clamped(1, 5)))
            }

            // Short reaction checks: right after the starter, and in the afternoon.
            if let starterTime {
                for h in [starterTime.timeIntervalSince(day) / 3600 + 0.1, 15.5] {
                    out.reactionTests.append(reactionTest(time: at(h), drift: drift(h), &rng))
                }
            }
        }
        return out
    }

    // MARK: Windows

    /// Feature value moved by drift in the "less steady" direction of the catalog.
    private static func value(_ key: String, _ base: Double, _ drift: Double, sensitivity: Double = 0.3,
                              _ person: SimulatedPerson, _ rng: inout SeededGenerator) -> Double {
        let noise = exp(person.featureNoise * gaussian(&rng))
        let factor = 1 + sensitivity * drift
        switch FeatureCatalog.info(key)?.direction {
        case .higherIsWorse?: return base * factor * noise
        case .lowerIsWorse?: return base / factor * noise
        default: return base * noise
        }
    }

    private static func keyboardWindow(start: Date, app: AppCategory, drift d: Double,
                                       _ p: SimulatedPerson, _ rng: inout SeededGenerator) -> KeyboardWindow {
        let p25 = value("kb.pauseMedian", 140, d, p, &rng)
        return KeyboardWindow(
            id: UUID(), start: start, duration: windowMinutes * 60, device: .builtIn, appCategory: app,
            keystrokes: Int(value("ctx.typingVolume", 900, d, p, &rng)),
            holdMedianMs: value("kb.holdMedian", 95, d, p, &rng),
            holdSpreadMs: value("kb.holdSpread", 18, d, p, &rng),
            pauseP25Ms: p25,
            pauseP50Ms: p25 * 1.6,
            pauseP75Ms: p25 * 1.6 + value("kb.pauseIQR", 160, d, p, &rng),
            pauseP90Ms: value("kb.pauseP90", 850, d, p, &rng),
            longPauseShare: value("kb.longPauseShare", 0.05, d, sensitivity: 0.5, p, &rng),
            deleteRate: value("kb.deleteRate", 0.08, d, sensitivity: 0.4, p, &rng),
            meanBurstLength: value("kb.burstLength", 42, d, p, &rng),
            duringCall: false,
            ikiMedianMs: value("kb.ikiMedian", 170, d, p, &rng),
            ikiMadMs: value("kb.ikiMAD", 55, d, p, &rng),
            ikiCV: value("kb.ikiCV", 0.38, d, p, &rng),
            ikiTailRatio: value("kb.ikiTail", 1.7, d, sensitivity: 0.2, p, &rng),
            preWordPauseMs: value("kb.preWordPause", 260, d, p, &rng),
            intraWordPauseMs: value("kb.intraWordPause", 150, d, p, &rng),
            correctionDepth: value("kb.correctionDepth", 1.6, d, p, &rng),
            longCorrectionShare: value("kb.correctionDepth", 0.06, d, sensitivity: 0.5, p, &rng))
    }

    private static func pointerWindow(start: Date, app: AppCategory, drift d: Double,
                                      _ p: SimulatedPerson, _ rng: inout SeededGenerator) -> PointerWindow {
        let clicks = 60 + Int(uniform(&rng) * 40)
        let misclickRate = value("pt.misclickRate", 0.03, d, sensitivity: 0.6, p, &rng)
        return PointerWindow(
            id: UUID(), start: start, duration: windowMinutes * 60, device: .builtIn, appCategory: app,
            moveEvents: 2000,
            speedPxPerSec: value("pt.speed", 520, d, p, &rng),
            pathEfficiency: min(0.99, value("pt.efficiency", 0.82, d, sensitivity: 0.1, p, &rng)),
            directionChangesPer1000Px: value("pt.directionChanges", 6, d, p, &rng),
            clicks: clicks,
            misclicks: Int((Double(clicks) * misclickRate).rounded()),
            scrollShare: value("pt.scrollShare", 0.2, d, p, &rng),
            duringCall: false,
            scrollReversalRate: value("pt.scrollReversals", 8, d, p, &rng),
            overshootShare: value("pt.overshoot", 0.18, d, sensitivity: 0.4, p, &rng),
            submovementsMedian: value("pt.submovements", 1.4, d, p, &rng),
            brakingShare: value("pt.braking", 0.3, d, sensitivity: 0.2, p, &rng),
            restJitterPx: value("pt.restJitter", 2.5, d, p, &rng))
    }

    private static func addCorrections(to w: inout KeyboardWindow, drift d: Double,
                                       _ p: SimulatedPerson, _ rng: inout SeededGenerator) {
        w.metrics = KeyboardWindow.currentMetrics
        w.correctionLoad = value("kb.correctionLoad", 0.11, d, sensitivity: 0.5, p, &rng)
        w.restartRate = value("kb.restarts", 1.2, d, sensitivity: 0.6, p, &rng)
        w.undoRate = value("kb.undoRate", 0.4, d, sensitivity: 0.4, p, &rng)
        w.correctionPauseMs = value("kb.correctionPause", 420, d, p, &rng)
    }

    private static func addMovement(to w: inout PointerWindow, drift d: Double,
                                    _ p: SimulatedPerson, _ rng: inout SeededGenerator) {
        w.metrics = PointerWindow.currentMetrics
        w.aimlessShare = min(0.95, value("pt.aimless", 0.3, d, sensitivity: 0.4, p, &rng))
        w.hesitationsPer1000Px = value("pt.hesitations", 0.9, d, p, &rng)
        w.paceCV = value("pt.paceSpread", 0.55, d, sensitivity: 0.25, p, &rng)
    }

    private static func cameraWindow(start: Date, drift d: Double,
                                     _ p: SimulatedPerson, _ rng: inout SeededGenerator) -> CameraWindow {
        let coverage = 0.2
        let minutes = windowMinutes * coverage
        let share = min(0.9, value("cam.lookAwayShare", 0.12, d, sensitivity: 0.6, p, &rng))
        var w = CameraWindow(
            id: UUID(), start: start, duration: windowMinutes * 60, coverage: coverage, noFaceShare: 0.05, lookAwayShare: share,
            lookAwayCount: Int((value("cam.lookAwayRate", 3, d, sensitivity: 0.5, p, &rng) * minutes).rounded()),
            lookAwayMeanDurationSec: value("cam.lookAwayDuration", 2.4, d, p, &rng),
            returnTimeMedianSec: value("cam.returnTime", 2, d, p, &rng),
            headUnrestDeg: value("cam.headUnrest", 4, d, p, &rng),
            blinkRatePerMin: value("cam.blinkRate", 14, d, p, &rng))
        w.presentLookAwayShare = share
        w.absenceShare = 0.04
        w.faceSizeMedian = 0.24 * exp(0.05 * gaussian(&rng))
        w.eyesUsedShare = 1
        w.gazeSpreadDeg = value("cam.gazeSpread", 5, d, p, &rng)
        w.lookDownShare = value("cam.lookDown", 0.05, d, sensitivity: 0.6, p, &rng)
        w.eyesClosedShare = value("cam.eyesClosed", 0.01, d, p, &rng)
        return w
    }

    private static func contextWindow(start: Date, drift d: Double, minutesSinceBreak: Double,
                                      _ p: SimulatedPerson, _ rng: inout SeededGenerator) -> ContextWindow {
        let active = min(900, 600 * exp(0.1 * gaussian(&rng)))
        let hours = active / 3600
        return ContextWindow(
            id: UUID(), start: start, duration: windowMinutes * 60,
            activeSeconds: active,
            appSwitches: Int((value("ctx.appSwitchRate", 40, d, sensitivity: 0.5, p, &rng) * hours).rounded()),
            dwellMedianSec: value("ctx.dwell", 70, d, p, &rng),
            idleLapses: Int((value("ctx.idleLapseRate", 12, d, sensitivity: 0.6, p, &rng) * hours).rounded()),
            idleLapseSeconds: 25 * value("ctx.idleLapseRate", 12, d, sensitivity: 0.6, p, &rng) * hours,
            minutesSinceBreak: minutesSinceBreak,
            keystrokes: Int(value("ctx.typingVolume", 3600, d, p, &rng) * hours),
            typingSessions: Int((value("ctx.typingSessions", 6, d, p, &rng) * hours).rounded()),
            duringCall: false)
    }

    private static func reactionTest(time: Date, drift d: Double, _ rng: inout SeededGenerator) -> ReactionTestResult {
        let median = 275 + 45 * d + 12 * gaussian(&rng)
        let lapses = max(0, Int((0.5 + 3 * d + 0.8 * gaussian(&rng)).rounded()))
        return ReactionTestResult(id: UUID(), time: time, trials: 20, medianMs: median, spreadMs: 30 + 15 * d,
                                  outlierShare: Double(lapses) / 20, lapses: lapses,
                                  slowest10Ms: median * (1.5 + 0.3 * d), falseStarts: 0, durationSec: 60,
                                  meanReciprocal: 1000 / median)
    }

    // MARK: Random

    static func gaussian(_ rng: inout SeededGenerator) -> Double {
        let u1 = max(Double.leastNonzeroMagnitude, uniform(&rng))
        let u2 = uniform(&rng)
        return sqrt(-2 * log(u1)) * cos(2 * .pi * u2)
    }

    static func uniform(_ rng: inout SeededGenerator) -> Double {
        Double(rng.next() >> 11) / Double(1 << 53)
    }
}

private extension Double {
    func clamped(_ lo: Double, _ hi: Double) -> Double { Swift.min(hi, Swift.max(lo, self)) }
    func rounded(toNearest step: Double) -> Double { (self / step).rounded() * step }
}

private extension Int {
    func clamped(_ lo: Int, _ hi: Int) -> Int { Swift.min(hi, Swift.max(lo, self)) }
}
