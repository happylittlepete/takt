import Foundation

/// Per-sample accumulation of face geometry. Holds numbers only, never pixels.
///
/// Frames are collected first and judged at the end of the sample: only then is it
/// clear whether the eyes could be read at all, and where the middle of the screen
/// is today (the lid angle and the chair move it from day to day).
struct FrameStats {
    /// Below this share of the usual eye opening the eyes are closed.
    static let blinkRatio = 0.6
    static let maxBlinkDuration = 0.5 // s; closed for longer is not a blink
    static let minimumOpenness = 10
    /// No face for at least this long = away from the desk, not looking away.
    static let absenceSeconds = 5.0
    /// Shorter excursions are measurement noise.
    static let minimumEpisode = 0.25
    /// Looking down for less than this is a glance at the keys.
    static let keyboardGlance = 1.5
    /// Eyes count only if they were readable in at least this share of the face frames.
    static let minimumEyeShare = 0.5
    /// How far today's middle of the screen may sit from the calibrated (or typical) one.
    static let centerDriftCalibrated = 10.0
    static let centerDriftTypical = 15.0
    /// Without eyes: head turned ~20° sideways or ~17° up or down is looking away.
    static let headExtents = GazeExtents(left: 14, right: 14, up: 11, down: 11)
    /// Head pitch of someone looking at a laptop screen, as Vision reports it.
    static let typicalPitch = 10.0

    private enum Content {
        case face(Face)
        case noFace
        case unusable(CameraProblem)
    }

    private struct Face {
        var yaw: Double?              // degrees
        var pitch: Double?
        var roll: Double?
        var eyes: (x: Double, y: Double)?
        var openness: Double?
        var size: Double?
    }

    var calibration: GazeCalibration?

    private var frames: [(t: Double, content: Content)] = []

    init(calibration: GazeCalibration? = nil) {
        self.calibration = calibration
    }

    /// - Parameters:
    ///   - angles: radians, as Vision reports them; nil if no face was found.
    ///   - eyeOpenness: mean height/width of both eye contours, nil if unavailable.
    ///   - eyes: pupil offset in half eye widths, nil if the eyes could not be read.
    mutating func add(time t: Double, angles: (yaw: Double?, pitch: Double?, roll: Double?)?,
                      eyeOpenness: Double?, faceSize: Double? = nil, eyes: (x: Double, y: Double)? = nil) {
        guard let angles else { frames.append((t, .noFace)); return }
        func degrees(_ v: Double?) -> Double? { v.map { $0 * 180 / .pi } }
        frames.append((t, .face(Face(yaw: degrees(angles.yaw), pitch: degrees(angles.pitch), roll: degrees(angles.roll),
                                     eyes: eyes, openness: eyeOpenness, size: faceSize))))
    }

    /// A frame that must not be judged: too dark, or somebody else in view.
    mutating func addUnusable(time t: Double, _ problem: CameraProblem) {
        frames.append((t, .unusable(problem)))
    }

    /// Set when most of the sample could not be judged. "No measurement" beats a guess.
    var problem: CameraProblem? {
        guard !frames.isEmpty else { return .noFrames }
        let reasons = frames.compactMap { frame -> CameraProblem? in
            if case .unusable(let reason) = frame.content { return reason }
            return nil
        }
        guard reasons.count * 2 > frames.count else { return nil }
        let dark = reasons.filter { $0 == .tooDark }.count
        return dark * 2 >= reasons.count ? .tooDark : .otherPerson
    }

    // MARK: Judging the sample

    func sample(duration: Double, endTime: Double) -> CameraSample {
        let faces = frames.compactMap { frame -> Face? in
            if case .face(let face) = frame.content { return face }
            return nil
        }
        let usable = frames.filter { if case .unusable = $0.content { false } else { true } }.count
        let reference = Self.openEye(faces)
        let withEyes = faces.filter { Self.readable($0, reference: reference) != nil }.count
        let eyesReadable = !faces.isEmpty && Double(withEyes) >= Self.minimumEyeShare * Double(faces.count)
        // Calibrated without eyes: then they did not help here, so measure the head alone.
        let eyesUsable = eyesReadable && calibration?.usesEyes != false

        let view = directions(eyesUsable: eyesUsable, reference: reference)
        let runs = analyzeRuns(view, endTime: endTime)
        let lids = analyzeLids(view, reference: reference)

        let faceFrames = faces.count
        let onScreen = view.filter { $0.direction == .screen }
        let spread: Double? = eyesUsable && onScreen.count >= 20 ? {
            let sx = RobustStats.mad(onScreen.map(\.x)), sy = RobustStats.mad(onScreen.map(\.y))
            return (sx * sx + sy * sy).squareRoot()
        }() : nil
        let unrest = [faces.compactMap(\.yaw), faces.compactMap(\.pitch), faces.compactMap(\.roll)]
            .map { RobustStats.standardDeviation($0) }
            .filter(\.isFinite)
        func median(_ values: [Double]) -> Double? { values.isEmpty ? nil : RobustStats.median(values) }
        let eyes = faces.compactMap { Self.readable($0, reference: reference) }

        return CameraSample(
            // Time that could not be judged is not measured time.
            duration: frames.isEmpty ? 0 : duration * Double(usable) / Double(frames.count),
            framesTotal: usable,
            framesWithFace: faceFrames,
            framesLookAway: runs.awayFrames,
            lookAwayEpisodesSec: runs.episodes,
            headUnrestDeg: unrest.isEmpty ? .nan : unrest.reduce(0) { $0 + $1 * $1 }.squareRoot(),
            blinks: lids.blinks,
            faceSeconds: runs.faceSeconds,
            absentSeconds: runs.absentSeconds,
            framesLookAwayPresent: runs.awayFrames,
            framesPresent: usable - runs.absentFrames,
            faceSizeMedian: median(faces.compactMap(\.size)),
            yawMedianDeg: median(faces.compactMap(\.yaw)),
            pitchMedianDeg: median(faces.compactMap(\.pitch)),
            eyeXMedian: eyesReadable ? median(eyes.map(\.x)) : nil,
            eyeYMedian: eyesReadable ? median(eyes.map(\.y)) : nil,
            framesWithEyes: eyesUsable ? faceFrames : 0,
            framesLookDown: runs.downFrames,
            gazeSpreadDeg: spread,
            eyesClosedSeconds: lids.closedSeconds,
            direction: Dictionary(grouping: view, by: \.direction).max { $0.value.count < $1.value.count }?.key)
    }

    /// Usual opening of the eyes in this sample; nil with too few frames.
    private static func openEye(_ faces: [Face]) -> Double? {
        let values = faces.compactMap(\.openness)
        return values.count >= minimumOpenness ? RobustStats.median(values) : nil
    }

    /// Pupils are not where they seem while the eye closes.
    private static func readable(_ face: Face, reference: Double?) -> (x: Double, y: Double)? {
        if let reference, let openness = face.openness, openness < reference * blinkRatio { return nil }
        return face.eyes
    }

    private struct View {
        var index: Int                // in `frames`
        var t: Double
        var x: Double
        var y: Double
        var openness: Double?
        var direction: GazeDirection
    }

    /// Direction of view of every face frame.
    private func directions(eyesUsable: Bool, reference: Double?) -> [View] {
        var view: [View] = []
        var held: (x: Double, y: Double)?     // last readable eyes, held through a blink
        for (i, frame) in frames.enumerated() {
            guard case .face(let face) = frame.content else { held = nil; continue }
            let yaw = face.yaw ?? 0, pitch = face.pitch ?? Self.typicalPitch
            var x = yaw, y = pitch
            if eyesUsable {
                let eyes = Self.readable(face, reference: reference) ?? held
                held = eyes
                (x, y) = GazeGeometry.combined(yaw: yaw, pitch: pitch, eyeX: eyes?.x ?? 0,
                                               eyeY: eyes?.y ?? GazeGeometry.levelEyeY)
            }
            view.append(View(index: i, t: frame.t, x: x, y: y, openness: face.openness, direction: .screen))
        }
        guard !view.isEmpty else { return view }

        // Most of the time you look at the screen, so the median of the sample shows where
        // it is today. It may move the known middle a little, never replace it.
        let base: (x: Double, y: Double) = eyesUsable
            ? (calibration?.centerX ?? 0, calibration?.centerY ?? Self.typicalPitch)
            : (calibration?.headYaw ?? 0, calibration?.headPitch ?? Self.typicalPitch)
        let limit = calibration == nil ? Self.centerDriftTypical : Self.centerDriftCalibrated
        func center(_ values: [Double], _ base: Double) -> Double {
            min(base + limit, max(base - limit, RobustStats.median(values)))
        }
        let cx = center(view.map(\.x), base.x), cy = center(view.map(\.y), base.y)
        let extents = eyesUsable ? (calibration?.extents ?? GazeGeometry.defaultExtents) : Self.headExtents

        // Median of three neighbours: one bad pupil does not make a look away.
        let xs = view.map(\.x), ys = view.map(\.y)
        func smooth(_ v: [Double], _ i: Int) -> Double {
            guard i > 0, i + 1 < v.count else { return v[i] }
            return max(min(v[i - 1], v[i]), min(max(v[i - 1], v[i]), v[i + 1]))
        }
        for i in view.indices {
            view[i].x = smooth(xs, i) - cx
            view[i].y = smooth(ys, i) - cy
            view[i].direction = GazeGeometry.direction(dx: view[i].x, dy: view[i].y, extents: extents)
        }
        return view
    }

    private struct Runs {
        var episodes: [Double] = []
        var awayFrames = 0
        var downFrames = 0
        var absentSeconds = 0.0
        var absentFrames = 0
        var faceSeconds = 0.0
    }

    /// Joins neighbouring frames into looks away and absences.
    private func analyzeRuns(_ view: [View], endTime: Double) -> Runs {
        enum Kind { case screen, away, noFace, unusable }
        var directions: [Int: GazeDirection] = [:]
        for v in view { directions[v.index] = v.direction }

        // Consecutive frames of one kind.
        var segments: [(kind: Kind, start: Double, end: Double, frames: Int, down: Int)] = []
        var out = Runs()
        for (i, frame) in frames.enumerated() {
            let kind: Kind = switch frame.content {
            case .noFace: .noFace
            case .unusable: .unusable
            case .face: directions[i] == .screen ? .screen : .away
            }
            let end = i + 1 < frames.count ? frames[i + 1].t : endTime
            if case .face = frame.content { out.faceSeconds += min(max(0, end - frame.t), 1) }
            let down = directions[i] == .down ? 1 : 0
            if let last = segments.last, last.kind == kind {
                segments[segments.count - 1].end = end
                segments[segments.count - 1].frames += 1
                segments[segments.count - 1].down += down
            } else {
                segments.append((kind, frame.t, end, 1, down))
            }
        }

        // A look away may lose the face for a moment and find it again: one episode.
        var open: (start: Double, end: Double, away: Int, down: Int, lostFace: Bool)?
        func close() {
            guard let episode = open else { return }
            open = nil
            let length = episode.end - episode.start
            let onlyDown = !episode.lostFace && episode.down == episode.away
            if length < Self.minimumEpisode || (onlyDown && length < Self.keyboardGlance) { return }
            out.episodes.append(length)
            out.awayFrames += episode.away
            out.downFrames += episode.down
        }
        for s in segments {
            switch s.kind {
            case .screen, .unusable:
                close()
            case .noFace where s.end - s.start >= Self.absenceSeconds:
                close()
                out.absentSeconds += s.end - s.start
                out.absentFrames += s.frames
            case .away, .noFace:
                let isAway = s.kind == .away
                open = (open?.start ?? s.start, s.end, (open?.away ?? 0) + (isAway ? s.frames : 0),
                        (open?.down ?? 0) + s.down, (open?.lostFace ?? false) || !isAway)
            }
        }
        close()
        return out
    }

    /// Blinks and longer closures, only while facing the screen (looking down lowers the lids).
    private func analyzeLids(_ view: [View], reference: Double?) -> (blinks: Int, closedSeconds: Double) {
        guard let reference else { return (0, 0) }
        var blinks = 0, closedSeconds = 0.0
        var closedSince: Double?
        for v in view {
            guard v.direction == .screen, let openness = v.openness else { closedSince = nil; continue }
            if openness < reference * Self.blinkRatio {
                if closedSince == nil { closedSince = v.t }
            } else if let since = closedSince {
                if v.t - since <= Self.maxBlinkDuration { blinks += 1 } else { closedSeconds += v.t - since }
                closedSince = nil
            }
        }
        if let since = closedSince, let last = view.last?.t, last - since > Self.maxBlinkDuration {
            closedSeconds += last - since
        }
        return (blinks, closedSeconds)
    }
}
