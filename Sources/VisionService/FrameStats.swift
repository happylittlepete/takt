import Foundation

/// Per-sample accumulation of face geometry. Holds numbers only, never pixels.
struct FrameStats {
    /// Head turned further than this from the built-in camera counts as "looking away".
    static let yawLimitRad = 0.35     // ~20°
    static let pitchLimitRad = 0.30   // ~17°
    static let blinkRatio = 0.6       // eye openness below 60% of running median = closed
    static let maxBlinkDuration = 0.5 // s
    static let opennessHistory = 30
    /// No face for at least this long = away from the desk, not looking away.
    static let absenceSeconds = 5.0

    /// Sitting position (radians); look-away is measured relative to it.
    var centerYawRad = 0.0
    var centerPitchRad = 0.0

    private(set) var frames = 0
    private(set) var faceFrames = 0
    private(set) var awayFrames = 0
    private var yaws: [Double] = []
    private var pitches: [Double] = []
    private var rolls: [Double] = []
    private var episodes: [Double] = []
    private var awayStart: Double?
    private var openness: [Double] = []
    private var eyeClosedSince: Double?
    private var blinks = 0
    private var lastFaceTime: Double?
    private var faceSeconds = 0.0
    private var noFaceSince: Double?
    private var noFaceFramesInRun = 0
    private var noFaceAwayFramesInRun = 0
    private var absentSeconds = 0.0
    private var absentFrames = 0
    private var faceSizes: [Double] = []
    private var lastFrameTime: Double?

    /// - Parameters:
    ///   - angles: radians; nil if no face was found.
    ///   - eyeOpenness: mean height/width of both eye contours, nil if unavailable.
    mutating func add(time t: Double, angles: (yaw: Double?, pitch: Double?, roll: Double?)?,
                      eyeOpenness: Double?, faceSize: Double? = nil) {
        frames += 1
        lastFrameTime = t
        guard let angles else {
            // No face usually means the head is turned far away: treat as look-away episode.
            // A long run without a face is reclassified as absence when it ends.
            if noFaceSince == nil { noFaceSince = t; noFaceFramesInRun = 0 }
            noFaceFramesInRun += 1
            markAway(true, at: t)
            lastFaceTime = nil
            return
        }
        closeNoFaceRun(at: t)
        faceFrames += 1
        if let faceSize { faceSizes.append(faceSize) }
        if let last = lastFaceTime { faceSeconds += min(t - last, 1) }
        lastFaceTime = t

        if let yaw = angles.yaw { yaws.append(yaw * 180 / .pi) }
        if let pitch = angles.pitch { pitches.append(pitch * 180 / .pi) }
        if let roll = angles.roll { rolls.append(roll * 180 / .pi) }

        let away = abs((angles.yaw ?? centerYawRad) - centerYawRad) > Self.yawLimitRad
            || abs((angles.pitch ?? centerPitchRad) - centerPitchRad) > Self.pitchLimitRad
        if away { awayFrames += 1 }
        markAway(away, at: t)

        if let eyeOpenness, !away { trackBlink(eyeOpenness, at: t) }
    }

    /// Ends a run of frames without a face. Long runs count as absence: they are
    /// removed from the look-away episodes.
    private mutating func closeNoFaceRun(at t: Double) {
        guard let since = noFaceSince else { return }
        noFaceSince = nil
        let length = t - since
        if length >= Self.absenceSeconds {
            absentSeconds += length
            absentFrames += noFaceFramesInRun
            // The look-away episode that started with this run is absence, not looking away.
            if let start = awayStart, start >= since - 0.2 { awayStart = nil }
        }
        noFaceFramesInRun = 0
    }

    private mutating func markAway(_ away: Bool, at t: Double) {
        if away {
            if awayStart == nil { awayStart = t }
        } else if let start = awayStart {
            episodes.append(t - start)
            awayStart = nil
        }
    }

    private mutating func trackBlink(_ value: Double, at t: Double) {
        openness.append(value)
        if openness.count > Self.opennessHistory { openness.removeFirst() }
        guard openness.count >= 10 else { return }
        let reference = RobustStats.median(openness)
        let closed = value < reference * Self.blinkRatio
        if closed {
            if eyeClosedSince == nil { eyeClosedSince = t }
        } else if let since = eyeClosedSince {
            if t - since <= Self.maxBlinkDuration { blinks += 1 }
            eyeClosedSince = nil
        }
    }

    func sample(duration: Double, endTime: Double) -> CameraSample {
        var copy = self
        copy.closeNoFaceRun(at: endTime)
        return copy.makeSample(duration: duration, endTime: endTime)
    }

    private func makeSample(duration: Double, endTime: Double) -> CameraSample {
        var allEpisodes = episodes
        if let start = awayStart { allEpisodes.append(endTime - start) }
        let unrest = [yaws, pitches, rolls]
            .map { RobustStats.standardDeviation($0) }
            .filter(\.isFinite)
        let unrestDeg = unrest.isEmpty ? Double.nan : unrest.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return CameraSample(
            duration: duration,
            framesTotal: frames,
            framesWithFace: faceFrames,
            framesLookAway: awayFrames,
            lookAwayEpisodesSec: allEpisodes,
            headUnrestDeg: unrestDeg,
            blinks: blinks,
            faceSeconds: faceSeconds,
            absentSeconds: absentSeconds,
            framesLookAwayPresent: awayFrames,
            framesPresent: frames - absentFrames,
            faceSizeMedian: faceSizes.isEmpty ? nil : RobustStats.median(faceSizes),
            yawMedianDeg: yaws.isEmpty ? nil : RobustStats.median(yaws),
            pitchMedianDeg: pitches.isEmpty ? nil : RobustStats.median(pitches)
        )
    }
}
