import Foundation

/// Coarse gaze: head angle plus eye angle, compared with where the screen is.
/// Answers "on the screen, or which way off it", never "where on the screen":
/// that would reveal what you read, and Takt does not want to know.
///
/// Pure geometry, no pixels. Angles are degrees in the unmirrored camera image:
/// x grows towards *your* left, y grows downwards.
enum GazeDirection: String, Codable, Sendable, CaseIterable {
    case screen, left, right, up, down

    var label: String {
        switch self {
        case .screen: "on the screen"
        case .left: "left of it"
        case .right: "right of it"
        case .up: "above it"
        case .down: "below it"
        }
    }
}

enum GazeGeometry {
    /// Pupil offset is measured in half eye widths (~15 mm); the pupil sits ~12 mm
    /// from the centre of the eyeball: sin(angle) = offset × 15 / 12.
    static let eyeRatio = 1.25
    /// The pupil of a level gaze sits a little above the line between the eye corners.
    static let levelEyeY = 0.2
    /// Screen edges as seen without calibration, and slack added on every side.
    static let defaultExtents = GazeExtents(left: 15, right: 15, up: 9, down: 12)
    static let margin = 6.0

    static func eyeDegrees(_ offset: Double) -> Double {
        asin(min(1, max(-1, offset * eyeRatio))) * 180 / .pi
    }

    /// Direction of view: where the head points plus where the eyes point within it.
    static func combined(yaw: Double, pitch: Double, eyeX: Double, eyeY: Double) -> (x: Double, y: Double) {
        (yaw + eyeDegrees(eyeX), pitch - eyeDegrees(eyeY - levelEyeY))
    }

    /// `dx`, `dy`: distance from the middle of the screen.
    static func direction(dx: Double, dy: Double, extents: GazeExtents) -> GazeDirection {
        // How far past the edge, as a multiple of that edge; the largest one names the direction.
        let over: [(GazeDirection, Double)] = [
            (.left, dx / (extents.left + margin)), (.right, -dx / (extents.right + margin)),
            (.down, dy / (extents.down + margin)), (.up, -dy / (extents.up + margin)),
        ]
        guard let worst = over.max(by: { $0.1 < $1.1 }), worst.1 > 1 else { return .screen }
        return worst.0
    }
}

/// Distance from the middle of the screen to its edges, degrees.
struct GazeExtents: Codable, Sendable, Hashable {
    var left: Double
    var right: Double
    var up: Double
    var down: Double
}

/// Where the screen is, as seen from your usual seat. Made by looking at five dots.
struct GazeCalibration: Codable, Sendable, Hashable {
    var date: Date
    /// Head angles while looking at the middle of the screen.
    var headYaw: Double
    var headPitch: Double
    /// Combined direction of the middle; nil if the eyes could not be read.
    var centerX: Double?
    var centerY: Double?
    var extents: GazeExtents
    /// Display setup it was made with; with another one it does not apply.
    var externalDisplay: Bool

    var usesEyes: Bool { centerX != nil }
}

enum CalibrationTarget: String, CaseIterable, Sendable, Identifiable {
    case center, left, right, top, bottom
    var id: String { rawValue }
}

/// What the camera saw while you looked at one dot.
struct CalibrationReading: Sendable, Hashable {
    var yaw: Double
    var pitch: Double
    var eyeX: Double?
    var eyeY: Double?
}

enum GazeCalibrator {
    /// Left and right edge closer together than this: the eyes were not followed
    /// (glasses, light) or did not move.
    static let minimumWidthDeg = 8.0
    static let extentRange = 5.0...35.0

    /// nil without a face at the centre dot. Falls back to head-only when the eyes
    /// do not separate the left edge from the right one.
    static func make(_ readings: [CalibrationTarget: CalibrationReading], externalDisplay: Bool,
                     now: Date = Date()) -> GazeCalibration? {
        guard let center = readings[.center] else { return nil }
        let headOnly = GazeCalibration(
            date: now, headYaw: center.yaw, headPitch: center.pitch, centerX: nil, centerY: nil,
            extents: GazeGeometry.defaultExtents, externalDisplay: externalDisplay)

        func point(_ target: CalibrationTarget) -> (x: Double, y: Double)? {
            guard let r = readings[target], let ex = r.eyeX, let ey = r.eyeY else { return nil }
            return GazeGeometry.combined(yaw: r.yaw, pitch: r.pitch, eyeX: ex, eyeY: ey)
        }
        guard let c = point(.center), let l = point(.left), let r = point(.right),
              l.x - r.x >= minimumWidthDeg else { return headOnly }

        func extent(_ value: Double?, _ fallback: Double) -> Double {
            guard let value, value > 0 else { return fallback }
            return min(max(value, extentRange.lowerBound), extentRange.upperBound)
        }
        var calibration = headOnly
        calibration.centerX = c.x
        calibration.centerY = c.y
        calibration.extents = GazeExtents(
            left: extent(l.x - c.x, GazeGeometry.defaultExtents.left),
            right: extent(c.x - r.x, GazeGeometry.defaultExtents.right),
            up: extent(point(.top).map { c.y - $0.y }, GazeGeometry.defaultExtents.up),
            down: extent(point(.bottom).map { $0.y - c.y }, GazeGeometry.defaultExtents.down))
        return calibration
    }
}

/// Why the camera delivered no measurement. Shown as is: "no measurement" beats a guess.
enum CameraProblem: String, Codable, Sendable {
    case notAllowed, noCamera, busy, noFrames, tooDark, otherPerson, serviceFailed

    var label: String {
        switch self {
        case .notAllowed: "camera access not allowed for TaktAgent"
        case .noCamera: "no built-in camera found"
        case .busy: "camera already measuring"
        case .noFrames: "the camera sent no pictures"
        case .tooDark: "too dark, or the camera is covered"
        case .otherPerson: "someone else was in view"
        case .serviceFailed: "the camera service did not answer"
        }
    }
}
