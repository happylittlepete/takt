import Foundation

/// The camera is on, but has not been able to follow you for a while. Reported by the
/// agent, so that a gap in the data does not go unnoticed for days.
struct CameraTrouble: Codable, Sendable, Hashable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        /// A face, but no pupils: glasses, glare, too far away. The head alone is measured.
        case eyesUnreadable
        case noFace, tooDark, noPictures, noAnswer

        var label: String {
            switch self {
            case .eyesUnreadable: "eyes not readable, head only"
            case .noFace: "no face in view"
            case .tooDark: "too dark, or covered"
            case .noPictures: "no pictures from the camera"
            case .noAnswer: "camera service does not answer"
            }
        }
    }

    var kind: Kind
    /// First and latest try of the run without a full measurement.
    var since: Date
    var last: Date
    var tries: Int

    /// Without a new try for this long it says nothing about now.
    static let staleAfter: TimeInterval = 60 * 60

    func isCurrent(_ now: Date) -> Bool { now.timeIntervalSince(last) < Self.staleAfter }
}

/// Watches the outcome of the samples. One bad sample is normal (you leaned back, a cloud
/// passed); a run of them is worth a word. Pure, so that every case can be tested.
struct CameraWatch: Sendable {
    static let minimumTries = 3
    static let minimumDuration: TimeInterval = 10 * 60
    /// Below this share of frames with a face, nobody was in view.
    static let minimumFaceShare = 0.1

    enum Outcome: Sendable, Equatable {
        case good
        case bad(CameraTrouble.Kind)
        /// Says nothing about the camera: somebody next to you, or a cause reported at once.
        case neutral
    }

    private var run: CameraTrouble?

    /// Set once the run is long enough.
    var trouble: CameraTrouble? {
        guard let run, run.tries >= Self.minimumTries,
              run.last.timeIntervalSince(run.since) >= Self.minimumDuration else { return nil }
        return run
    }

    mutating func record(_ outcome: Outcome, at time: Date) {
        switch outcome {
        case .neutral: return
        case .good: run = nil
        case .bad(let kind):
            // Yesterday evening's dark room is not the start of this morning's trouble.
            if var current = run, current.isCurrent(time) {
                current.kind = kind
                current.last = time
                current.tries += 1
                run = current
            } else {
                run = CameraTrouble(kind: kind, since: time, last: time, tries: 1)
            }
        }
    }

    /// - Parameter expectsEyes: false if the calibration settled for the head alone.
    static func outcome(of reply: CaptureReply, expectsEyes: Bool) -> Outcome {
        if let sample = reply.sample {
            guard sample.framesTotal > 0 else { return .neutral }
            if Double(sample.framesWithFace) < minimumFaceShare * Double(sample.framesTotal) { return .bad(.noFace) }
            return expectsEyes && (sample.framesWithEyes ?? 0) == 0 ? .bad(.eyesUnreadable) : .good
        }
        return switch reply.problem {
        case .tooDark: .bad(.tooDark)
        case .noFrames: .bad(.noPictures)
        case .busy, .serviceFailed: .bad(.noAnswer)
        case .notAllowed, .noCamera, .otherPerson, nil: .neutral
        }
    }
}
