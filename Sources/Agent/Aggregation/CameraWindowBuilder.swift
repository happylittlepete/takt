import Foundation

/// Combines the camera samples of one window into a `CameraWindow`.
enum CameraWindowBuilder {
    /// Look-aways longer than this count as a real distraction for "return time".
    static let returnThreshold = 1.0

    static func make(samples: [CameraSample], start: Date, duration: TimeInterval,
                     center: (yaw: Double, pitch: Double)? = nil) -> CameraWindow? {
        let frames = samples.reduce(0) { $0 + $1.framesTotal }
        guard frames > 0, duration > 0 else { return nil }
        let faceFrames = samples.reduce(0) { $0 + $1.framesWithFace }
        let awayFrames = samples.reduce(0) { $0 + $1.framesLookAway }
        let measured = samples.reduce(0) { $0 + $1.duration }
        let faceSeconds = samples.reduce(0) { $0 + $1.faceSeconds }
        let episodes = samples.flatMap(\.lookAwayEpisodesSec)
        let longEpisodes = episodes.filter { $0 >= returnThreshold }
        let unrestWeighted = samples.reduce(0.0) { acc, s in
            s.headUnrestDeg.isFinite ? acc + s.headUnrestDeg * Double(s.framesWithFace) : acc
        }
        let blinks = samples.reduce(0) { $0 + $1.blinks }
        let absent = samples.reduce(0.0) { $0 + ($1.absentSeconds ?? 0) }
        let presentFrames = samples.reduce(0) { $0 + ($1.framesPresent ?? $1.framesTotal) }
        let presentAway = samples.reduce(0) { $0 + ($1.framesLookAwayPresent ?? $1.framesLookAway) }
        let faceSizes = samples.compactMap(\.faceSizeMedian)
        let pitches = samples.compactMap(\.pitchMedianDeg)
        let yaws = samples.compactMap(\.yawMedianDeg)

        var window = CameraWindow(
            id: UUID(),
            start: start,
            duration: duration,
            coverage: min(1, measured / duration),
            noFaceShare: 1 - Double(faceFrames) / Double(frames),
            lookAwayShare: faceFrames > 0 ? Double(awayFrames) / Double(faceFrames) : .nan,
            lookAwayCount: episodes.count,
            lookAwayMeanDurationSec: episodes.isEmpty ? 0 : episodes.reduce(0, +) / Double(episodes.count),
            returnTimeMedianSec: longEpisodes.isEmpty ? .nan : RobustStats.median(longEpisodes),
            headUnrestDeg: faceFrames > 0 ? unrestWeighted / Double(faceFrames) : .nan,
            blinkRatePerMin: faceSeconds > 0 ? Double(blinks) / (faceSeconds / 60) : .nan
        )
        if measured > 0 { window.absenceShare = min(1, absent / measured) }
        if presentFrames > 0, faceFrames > 0 {
            window.presentLookAwayShare = Double(presentAway) / Double(faceFrames)
        }
        if !faceSizes.isEmpty { window.faceSizeMedian = RobustStats.median(faceSizes) }
        if let center = center {
            if !pitches.isEmpty { window.relativePitchDeg = RobustStats.median(pitches) - center.pitch }
            if !yaws.isEmpty { window.relativeYawDeg = RobustStats.median(yaws) - center.yaw }
        }
        if faceFrames > 0 {
            window.eyesUsedShare = Double(samples.reduce(0) { $0 + ($1.framesWithEyes ?? 0) }) / Double(faceFrames)
            window.lookDownShare = Double(samples.reduce(0) { $0 + ($1.framesLookDown ?? 0) }) / Double(faceFrames)
        }
        let spreads = samples.compactMap(\.gazeSpreadDeg)
        if !spreads.isEmpty { window.gazeSpreadDeg = RobustStats.median(spreads) }
        let closed = samples.compactMap(\.eyesClosedSeconds)
        if !closed.isEmpty, faceSeconds > 0 { window.eyesClosedShare = min(1, closed.reduce(0, +) / faceSeconds) }
        return window
    }
}
