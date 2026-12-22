import AppKit
import SwiftUI

/// Shows Takt where your screen is: five dots, about 15 seconds. The camera measures
/// head and eye angles while you look at each; only the resulting angles are kept.
@MainActor
@Observable
final class CalibrationController {
    enum Phase: Equatable {
        case looking(CalibrationTarget)
        case done(withEyes: Bool)
        case failed(String)
    }

    private(set) var phase: Phase = .looking(.center)
    private(set) var isRunning = false

    /// Time for the eyes to arrive at a dot before it counts.
    private static let settle: Duration = .milliseconds(900)
    private static let measureSeconds = 1.2
    private static let attempts = 3

    private var window: NSWindow?
    private var task: Task<Void, Never>?

    /// Covers the screen the settings are open on: the one being calibrated.
    func start(model: AppModel) {
        guard !isRunning, let screen = NSApp.keyWindow?.screen ?? NSScreen.main else { return }
        isRunning = true
        phase = .looking(.center)
        let window = OverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.setFrame(screen.frame, display: true)
        window.onCancel = { [weak self] in self?.close() }
        window.contentView = NSHostingView(rootView: CalibrationOverlay(controller: self))
        window.makeKeyAndOrderFront(nil)
        self.window = window
        task = Task { await run(model: model) }
    }

    func close() {
        task?.cancel()
        task = nil
        window?.orderOut(nil)
        window = nil
        isRunning = false
    }

    private func run(model: AppModel) async {
        var readings: [CalibrationTarget: CalibrationReading] = [:]
        for target in CalibrationTarget.allCases {
            phase = .looking(target)
            try? await Task.sleep(for: Self.settle)
            for attempt in 1...Self.attempts {
                let preview = await model.cameraPreview(seconds: Self.measureSeconds)
                guard !Task.isCancelled else { return }
                if let reading = preview?.reading {
                    // The edges are only useful with eyes; try again before accepting less.
                    readings[target] = reading
                    if reading.eyeX != nil { break }
                } else if attempt == Self.attempts, target == .center {
                    phase = .failed(Self.explain(preview))
                    return
                }
            }
        }
        let external = model.status?.devices?.externalDisplay ?? false
        guard let calibration = GazeCalibrator.make(readings, externalDisplay: external) else {
            phase = .failed("No face was found. Sit as you usually do, with light from the front.")
            return
        }
        var config = model.cameraConfig
        config.setCalibration(calibration)
        await model.setCameraConfig(config)
        guard !Task.isCancelled else { return }
        phase = .done(withEyes: calibration.usesEyes)
    }

    private static func explain(_ preview: CameraPreview?) -> String {
        guard let preview else { return "The sensor agent did not answer." }
        if let reason = preview.pauseReason { return "Not possible right now: \(reason.label)." }
        if let problem = preview.problem { return "Not possible right now: \(problem.label)." }
        return "No face was found. Sit as you usually do, with light from the front."
    }
}

/// Borderless windows do not take keys by default; this one needs Escape.
private final class OverlayWindow: NSWindow {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel() }
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\u{1B}" { onCancel() } else { super.keyDown(with: event) }
    }
}

private struct CalibrationOverlay: View {
    let controller: CalibrationController

    var body: some View {
        ZStack {
            Color.ink.ignoresSafeArea()
            switch controller.phase {
            case .looking(let target):
                dot(target)
                VStack(spacing: 6) {
                    Text("Look at the dot").font(.title2)
                    Text("Move your eyes as you usually would. Esc cancels.").font(.callout).opacity(0.7)
                }
                .foregroundStyle(.white)
                .offset(y: 90)
            case .done(let withEyes):
                message(title: "Calibrated",
                        text: withEyes
                            ? "Takt can now tell looking at this screen from looking past it."
                            : "Takt could not follow your eyes, often because of glasses or light. It uses the angle of your head alone, which misses short glances.")
            case .failed(let reason):
                message(title: "Not calibrated", text: reason)
            }
        }
    }

    private func dot(_ target: CalibrationTarget) -> some View {
        GeometryReader { geo in
            let inset: CGFloat = 40
            let position: CGPoint = switch target {
            case .center: CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            case .left: CGPoint(x: inset, y: geo.size.height / 2)
            case .right: CGPoint(x: geo.size.width - inset, y: geo.size.height / 2)
            case .top: CGPoint(x: geo.size.width / 2, y: inset)
            case .bottom: CGPoint(x: geo.size.width / 2, y: geo.size.height - inset)
            }
            Circle().fill(.white)
                .frame(width: 26, height: 26)
                .overlay(Circle().fill(Color.ink).frame(width: 7, height: 7))
                .position(position)
                .animation(.easeInOut(duration: 0.4), value: target)
        }
        .accessibilityHidden(true)
    }

    private func message(title: String, text: String) -> some View {
        VStack(spacing: 14) {
            Text(title).font(.largeTitle.bold())
            Text(text).frame(maxWidth: 460).multilineTextAlignment(.center)
            Button("Close") { controller.close() }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
        }
        .foregroundStyle(.white)
    }
}
