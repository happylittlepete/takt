import AVFoundation
import QuartzCore
import Vision

/// Captures a short burst from the built-in camera at low resolution and frame rate,
/// runs face geometry through Vision, and releases each frame right after analysis.
/// No frame is ever copied, written to disk, or sent across XPC.
///
/// TODO: Eye tracking is not implemented. "Looking away" comes from the head angle
/// alone; eyes that move while the head stays still go unnoticed. The landmarks
/// request below also returns pupil points, which are ignored for now. Plan and
/// limits: docs/roadmap.md.
final class CameraAnalyzer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    static let framesPerSecond: Int32 = 10   // enough for blinks (100–400 ms) and head pose
    static let slowFrameLimit = 0.5          // s per frame; repeated overruns end the sample

    private let queue = DispatchQueue(label: "io.github.happylittlepete.takt.vision.capture", qos: .utility)
    private let session = AVCaptureSession()
    private var configured = false

    // Queue-confined.
    private var completion: (@Sendable (CameraSample?) -> Void)?
    private var startTime: CFTimeInterval = 0
    private var endTime: CFTimeInterval = 0
    private var lastProcessed: CFTimeInterval = 0
    private var slowFrames = 0
    private var stats = FrameStats()
    private var config = VisionConfig.neutral

    private func makeStats() -> FrameStats {
        var s = FrameStats()
        s.centerYawRad = config.centerYawDeg * .pi / 180
        s.centerPitchRad = config.centerPitchDeg * .pi / 180
        return s
    }

    func capture(seconds: Double, config: VisionConfig = .neutral,
                 completion: @escaping @Sendable (CameraSample?) -> Void) {
        queue.async { [self] in
            guard self.completion == nil else { completion(nil); return }
            guard authorize(), configureIfNeeded() else { completion(nil); return }
            self.completion = completion
            self.config = config
            stats = makeStats()
            slowFrames = 0
            startTime = CACurrentMediaTime()
            endTime = startTime + seconds
            lastProcessed = 0
            session.startRunning()
        }
    }

    func cancel() {
        queue.async { [self] in finish(deliver: false) }
    }

    // MARK: Setup

    private func authorize() -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            // Prompt is attributed to the responsible process (the agent). Try again next sample.
            AVCaptureDevice.requestAccess(for: .video) { _ in }
            return false
        default:
            return false
        }
    }

    private func configureIfNeeded() -> Bool {
        if configured { return true }
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified)
        guard let device = discovery.devices.first,
              let input = try? AVCaptureDeviceInput(device: device)
        else { return false }

        session.beginConfiguration()
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        guard session.canAddInput(input) else { session.commitConfiguration(); return false }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { session.commitConfiguration(); return false }
        session.addOutput(output)
        session.commitConfiguration()

        // Throttle the sensor itself where supported; frames are also skipped in software.
        if (try? device.lockForConfiguration()) != nil {
            let frameDuration = CMTime(value: 1, timescale: Self.framesPerSecond)
            let supported = device.activeFormat.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= Double(Self.framesPerSecond) && $0.maxFrameRate >= Double(Self.framesPerSecond)
            }
            if supported {
                device.activeVideoMinFrameDuration = frameDuration
                device.activeVideoMaxFrameDuration = frameDuration
            }
            device.unlockForConfiguration()
        }
        configured = true
        return true
    }

    // MARK: Frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard completion != nil else { return }
        let now = CACurrentMediaTime()
        if now >= endTime { finish(deliver: true); return }
        guard now - lastProcessed >= 0.9 / Double(Self.framesPerSecond) else { return }
        lastProcessed = now
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        analyze(pixelBuffer, at: now - startTime)

        if CACurrentMediaTime() - now > Self.slowFrameLimit {
            slowFrames += 1
            if slowFrames >= 5 { finish(deliver: true) }
        }
        // pixelBuffer goes out of scope here and is returned to the capture pool.
    }

    private func analyze(_ pixelBuffer: CVPixelBuffer, at t: Double) {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        let faces = VNDetectFaceRectanglesRequest()
        faces.revision = VNDetectFaceRectanglesRequestRevision3
        do {
            try handler.perform([faces])
        } catch {
            stats.add(time: t, angles: nil, eyeOpenness: nil)
            return
        }
        // Only the largest face: other people in view are ignored. Geometry only, no identity.
        guard let face = faces.results?.max(by: { Self.area($0) < Self.area($1) }) else {
            stats.add(time: t, angles: nil, eyeOpenness: nil)
            return
        }

        let landmarks = VNDetectFaceLandmarksRequest()
        landmarks.inputFaceObservations = [face]
        try? handler.perform([landmarks])
        let openness = landmarks.results?.first?.landmarks.flatMap(Self.eyeOpenness)

        stats.add(
            time: t,
            angles: (face.yaw?.doubleValue, face.pitch?.doubleValue, face.roll?.doubleValue),
            eyeOpenness: openness,
            faceSize: Double(face.boundingBox.width))
    }

    private func finish(deliver: Bool) {
        guard let completion else { return }
        self.completion = nil
        session.stopRunning()
        let now = CACurrentMediaTime()
        let sample = stats.sample(duration: now - startTime, endTime: now - startTime)
        stats = makeStats()
        completion(deliver ? sample : nil)
    }

    private static func area(_ face: VNFaceObservation) -> CGFloat {
        face.boundingBox.width * face.boundingBox.height
    }

    /// Height/width of the eye contour bounding box, averaged over both eyes.
    private static func eyeOpenness(_ landmarks: VNFaceLandmarks2D) -> Double? {
        let ratios = [landmarks.leftEye, landmarks.rightEye].compactMap { region -> Double? in
            guard let points = region?.normalizedPoints, points.count >= 4 else { return nil }
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max(),
                  maxX > minX else { return nil }
            return Double((maxY - minY) / (maxX - minX))
        }
        return ratios.isEmpty ? nil : ratios.reduce(0, +) / Double(ratios.count)
    }
}
