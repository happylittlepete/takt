import CoreVideo
import Vision

/// Turns one camera frame into numbers: head angles, pupil offsets, eye opening, face size.
/// Geometry only. Nothing here can tell who is in the picture.
enum FaceReader {
    /// Mean brightness (0–255) below which the frame is not judged: dark room or covered camera.
    static let minimumLuma = 28.0
    /// A second face at least this wide, relative to the largest one, is somebody at the desk
    /// and not somebody walking past in the background.
    static let companionRatio = 0.6
    static let minimumLandmarkConfidence: Float = 0.4
    /// Eyes narrower than this (half width, px) are too coarse to read.
    static let minimumEyeHalfWidth = 5.0
    /// Both eyes point the same way. If they seem not to, it is glare or a bad fit.
    static let maximumEyeDisagreement = 0.5
    static let plausibleOffset = 1.1

    static func read(_ pixelBuffer: CVPixelBuffer, at t: Double, into stats: inout FrameStats) {
        if let luma = meanLuma(pixelBuffer), luma < minimumLuma {
            stats.addUnusable(time: t, .tooDark)
            return
        }
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        let faces = VNDetectFaceRectanglesRequest()
        faces.revision = VNDetectFaceRectanglesRequestRevision3
        guard (try? handler.perform([faces])) != nil,
              let found = faces.results?.sorted(by: { $0.boundingBox.width > $1.boundingBox.width }),
              let face = found.first else {
            stats.add(time: t, angles: nil, eyeOpenness: nil)
            return
        }
        if found.count > 1, found[1].boundingBox.width >= face.boundingBox.width * companionRatio {
            stats.addUnusable(time: t, .otherPerson)
            return
        }

        let request = VNDetectFaceLandmarksRequest()
        request.inputFaceObservations = [face]
        try? handler.perform([request])
        let landmarks = request.results?.first?.landmarks
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        let eyes = landmarks.map { readEyes($0, imageSize: size, yaw: face.yaw?.doubleValue ?? 0) }

        stats.add(time: t,
                  angles: (face.yaw?.doubleValue, face.pitch?.doubleValue, face.roll?.doubleValue),
                  eyeOpenness: eyes?.openness,
                  faceSize: Double(face.boundingBox.width),
                  eyes: eyes?.offset)
    }

    // MARK: Eyes

    private struct Eye {
        var x: Double, y: Double, openness: Double, halfWidth: Double
    }

    private static func readEyes(_ landmarks: VNFaceLandmarks2D, imageSize: CGSize,
                                 yaw: Double) -> (openness: Double?, offset: (x: Double, y: Double)?) {
        let left = eye(landmarks.leftEye, landmarks.leftPupil, imageSize)
        let right = eye(landmarks.rightEye, landmarks.rightPupil, imageSize)
        let both = [left, right].compactMap { $0 }
        guard !both.isEmpty else { return (nil, nil) }
        let openness = both.reduce(0) { $0 + $1.openness } / Double(both.count)

        guard landmarks.confidence >= minimumLandmarkConfidence, let left, let right else { return (openness, nil) }
        // With the head turned far, the nearer eye is the reliable one.
        if abs(yaw) > 0.5 {
            let near = left.halfWidth >= right.halfWidth ? left : right
            return (openness, plausible(near) ? (near.x, near.y) : nil)
        }
        guard plausible(left), plausible(right),
              abs(left.x - right.x) <= maximumEyeDisagreement,
              abs(left.y - right.y) <= maximumEyeDisagreement else { return (openness, nil) }
        return (openness, ((left.x + right.x) / 2, (left.y + right.y) / 2))
    }

    private static func plausible(_ eye: Eye) -> Bool {
        eye.halfWidth >= minimumEyeHalfWidth && abs(eye.x) <= plausibleOffset && abs(eye.y) <= plausibleOffset
    }

    /// Pupil position relative to the line between the corners of the eye, in half eye
    /// widths. Along that line, so a tilted head does not matter.
    private static func eye(_ contour: VNFaceLandmarkRegion2D?, _ pupil: VNFaceLandmarkRegion2D?,
                            _ imageSize: CGSize) -> Eye? {
        guard let points = contour?.pointsInImage(imageSize: imageSize), points.count >= 4,
              let center = pupil?.pointsInImage(imageSize: imageSize).first,
              let a = points.min(by: { $0.x < $1.x }), let b = points.max(by: { $0.x < $1.x }) else { return nil }
        let half = Double(hypot(b.x - a.x, b.y - a.y)) / 2
        guard half > 0 else { return nil }
        let ux = Double(b.x - a.x) / (2 * half), uy = Double(b.y - a.y) / (2 * half)
        let mx = Double(a.x + b.x) / 2, my = Double(a.y + b.y) / 2
        func across(_ p: CGPoint) -> Double { (Double(p.y) - my) * ux - (Double(p.x) - mx) * uy }
        let heights = points.map(across)
        return Eye(x: ((Double(center.x) - mx) * ux + (Double(center.y) - my) * uy) / half,
                   y: across(center) / half,
                   openness: ((heights.max() ?? 0) - (heights.min() ?? 0)) / (2 * half),
                   halfWidth: half)
    }

    // MARK: Light

    /// Every 16th pixel of the brightness plane. One number, no picture.
    private static func meanLuma(_ buffer: CVPixelBuffer) -> Double? {
        guard CVPixelBufferGetPlaneCount(buffer) >= 1,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0, count = 0
        for y in Swift.stride(from: 0, to: height, by: 16) {
            for x in Swift.stride(from: 0, to: width, by: 16) {
                sum += Int(pixels[y * stride + x])
                count += 1
            }
        }
        return count > 0 ? Double(sum) / Double(count) : nil
    }
}
