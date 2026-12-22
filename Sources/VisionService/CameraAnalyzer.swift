import AVFoundation
import QuartzCore

/// Runs the built-in camera for one short sample at a low frame rate, hands each frame to
/// `FaceReader` and releases it right after. No frame is ever copied, written to disk, or
/// sent across XPC.
///
/// The camera stops by itself in every case: at the end of a sample, when no frames
/// arrive, on cancel, and when the agent goes away.
final class CameraAnalyzer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    static let framesPerSecond: Int32 = 10   // enough for blinks (100–400 ms) and looks away
    static let slowFrameLimit = 0.5          // s per frame; repeated overruns end the sample
    /// The first moments after switching on are too dark to judge (auto exposure).
    static let warmUp = 0.6
    /// Extra time for the camera to start before a sample is given up.
    static let startSlack = 4.0
    static let maximumHold = 3.0

    private let queue = DispatchQueue(label: "io.github.happylittlepete.takt.vision.capture", qos: .utility)
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private var configured = false

    // Queue-confined.
    private var completion: (@Sendable (CaptureReply) -> Void)?
    private var generation = 0
    private var seconds = 0.0
    private var hold = 0.0
    private var firstFrame: CFTimeInterval?
    private var lastProcessed: CFTimeInterval = 0
    private var slowFrames = 0
    private var stats = FrameStats()

    // MARK: Commands

    /// Asks for camera access if macOS has not asked yet. Never starts the camera.
    func prepare(completion: @escaping @Sendable (CameraProblem?) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            completion(Self.builtInCamera() == nil ? .noCamera : nil)
        case .notDetermined:
            // The prompt names the responsible process: the agent.
            AVCaptureDevice.requestAccess(for: .video) { granted in
                completion(granted ? (Self.builtInCamera() == nil ? .noCamera : nil) : .notAllowed)
            }
        default:
            completion(.notAllowed)
        }
    }

    func capture(seconds: Double, config: VisionConfig, completion: @escaping @Sendable (CaptureReply) -> Void) {
        prepare { [self] problem in
            queue.async { [self] in
                if let problem { completion(CaptureReply(problem: problem)); return }
                guard self.completion == nil else { completion(CaptureReply(problem: .busy)); return }
                guard configureIfNeeded() else { completion(CaptureReply(problem: .noCamera)); return }
                self.completion = completion
                self.seconds = seconds
                hold = min(max(0, config.holdSeconds), Self.maximumHold)
                stats = FrameStats(calibration: config.calibration)
                slowFrames = 0
                lastProcessed = 0
                generation += 1
                // Still warm from the sample before: every frame counts.
                firstFrame = session.isRunning ? CACurrentMediaTime() - Self.warmUp : nil
                if !session.isRunning { session.startRunning() }

                let current = generation
                queue.asyncAfter(deadline: .now() + seconds + Self.warmUp + Self.startSlack) { [weak self] in
                    guard let self, self.generation == current, self.completion != nil else { return }
                    self.finish()
                }
            }
        }
    }

    /// Stops the camera now and drops the sample.
    func cancel() {
        queue.async { [self] in
            generation += 1
            let pending = completion
            completion = nil
            stats = FrameStats()
            if session.isRunning { session.stopRunning() }
            pending?(CaptureReply())
        }
    }

    // MARK: Setup

    /// Built-in camera only: never an iPhone or a webcam that points elsewhere.
    private static func builtInCamera() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified).devices.first
    }

    private func configureIfNeeded() -> Bool {
        if configured { return true }
        guard let device = Self.builtInCamera(), let input = try? AVCaptureDeviceInput(device: device) else { return false }

        session.beginConfiguration()
        for old in session.inputs { session.removeInput(old) }
        for old in session.outputs { session.removeOutput(old) }
        // Pupils need pixels: at 640 × 480 one pixel is about 5° of gaze, at 720p under 3°.
        for preset in [AVCaptureSession.Preset.hd1280x720, .vga640x480] where session.canSetSessionPreset(preset) {
            session.sessionPreset = preset
            break
        }
        guard session.canAddInput(input) else { session.commitConfiguration(); return false }
        session.addInput(input)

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
        let start = firstFrame ?? now
        firstFrame = start
        let t = now - start - Self.warmUp
        guard t >= 0 else { return }
        if t >= seconds { finish(); return }
        guard now - lastProcessed >= 0.9 / Double(Self.framesPerSecond) else { return }
        lastProcessed = now
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        autoreleasepool { FaceReader.read(pixelBuffer, at: t, into: &stats) }

        if CACurrentMediaTime() - now > Self.slowFrameLimit {
            slowFrames += 1
            if slowFrames >= 5 { finish() }
        }
        // pixelBuffer goes out of scope here and is returned to the capture pool.
    }

    private func finish() {
        guard let completion else { return }
        self.completion = nil
        generation += 1
        let measured = firstFrame.map { min(seconds, max(0, CACurrentMediaTime() - $0 - Self.warmUp)) } ?? 0
        let problem = stats.problem
        let sample = stats.sample(duration: measured, endTime: measured)
        stats = FrameStats()

        if problem == .noFrames {
            // Lid closed or camera gone: set up from scratch next time.
            session.stopRunning()
            configured = false
        } else if hold > 0 {
            let current = generation
            queue.asyncAfter(deadline: .now() + hold) { [weak self] in
                guard let self, self.generation == current else { return }
                self.session.stopRunning()
            }
        } else {
            session.stopRunning()
        }
        completion(CaptureReply(sample: problem == nil ? sample : nil, problem: problem))
    }
}
