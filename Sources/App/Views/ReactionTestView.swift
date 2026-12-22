import AppKit
import QuartzCore
import SwiftUI

/// 3-minute Psychomotor Vigilance Task: a counter appears after 2–10 s; press space
/// (or click) as fast as possible. Response times come from the key event's own
/// timestamp, not from when SwiftUI gets around to handling it.
struct ReactionTestView: View {
    @Environment(AppModel.self) private var model
    @State private var engine = PVTEngine()

    var body: some View {
        VStack(spacing: 18) {
            Text(engine.instruction).font(.title3)

            ZStack {
                RoundedRectangle(cornerRadius: 16)
                    .fill(engine.phase == .go ? Color.drift.opacity(0.14) : Color.secondary.opacity(0.08))
                if engine.phase == .go {
                    TimelineView(.animation) { context in
                        Text("\(engine.elapsedMs(at: context.date))")
                            .font(.system(size: 64, weight: .bold, design: .monospaced))
                            .foregroundStyle(.drift)
                    }
                } else if engine.phase == .feedback, let last = engine.reactionTimes.last {
                    Text("\(Int(last)) ms")
                        .font(.system(size: 48, weight: .semibold, design: .monospaced))
                        .foregroundStyle(last > PVTScoring.lapseMs ? Color.drift : Color.primary)
                } else if engine.phase == .falseStart {
                    Text("Too early").font(.title).foregroundStyle(.drift)
                }
            }
            .frame(width: 320, height: 180)
            .contentShape(Rectangle())

            if engine.isRunning {
                ProgressView(value: engine.progress)
                Text("\(engine.reactionTimes.count) responses · \(engine.falseStarts) early")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if let result = engine.result {
                VStack(spacing: 4) {
                    Text("Median \(Int(result.medianMs)) ms · Slow responses (> 500 ms): \(result.lapses ?? 0)")
                    Text("Slowest 10 %: \(Int(result.slowest10Ms ?? 0)) ms · Early presses: \(result.falseStarts ?? 0)")
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Picker("Length", selection: $engine.durationSec) {
                    Text("Full check (3 min)").tag(180.0)
                    Text("Short check (1 min)").tag(60.0)
                }
                .labelsHidden()
                .frame(width: 190)
                .disabled(engine.isRunning)
                Button(engine.isRunning ? "Cancel" : "Start") {
                    engine.isRunning ? engine.cancel() : engine.start()
                }
                .keyboardShortcut(engine.isRunning ? .cancelAction : .defaultAction)
            }
            Text("Twice a day works well, for example 2 h and 6 h after a starter.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(30)
        .frame(width: 420)
        .onChange(of: engine.result) { _, result in
            if let result { model.saveReactionTest(result) }
        }
        .onDisappear { engine.cancel() }
    }
}

@MainActor
@Observable
final class PVTEngine {
    enum Phase { case idle, waiting, go, feedback, falseStart, done }

    static let isiRange = 2.0...10.0
    static let feedbackSeconds = 1.0

    var durationSec = 60.0
    private(set) var phase: Phase = .idle
    private(set) var reactionTimes: [Double] = []
    private(set) var falseStarts = 0
    private(set) var result: ReactionTestResult?
    private(set) var startTime: CFTimeInterval = 0
    private var stimulusTime: CFTimeInterval = 0
    private var pending: Task<Void, Never>?
    private var monitor: Any?
    private var progressTick = 0.0

    var isRunning: Bool { phase != .idle && phase != .done }
    var progress: Double { min(1, (progressTick - startTime) / durationSec) }

    var instruction: String {
        switch phase {
        case .idle: "Press space as soon as the number appears."
        case .waiting, .feedback, .falseStart: "Keep your eyes on the screen…"
        case .go: "Now"
        case .done: "Done."
        }
    }

    func elapsedMs(at date: Date) -> Int {
        Int(max(0, CACurrentMediaTime() - stimulusTime) * 1000)
    }

    func start() {
        reactionTimes = []
        falseStarts = 0
        result = nil
        startTime = CACurrentMediaTime()
        progressTick = startTime
        installMonitor()
        scheduleStimulus()
    }

    func cancel() {
        pending?.cancel()
        removeMonitor()
        if isRunning { phase = .idle }
    }

    /// NSEvent.timestamp and CACurrentMediaTime share the same uptime clock.
    private func respond(at timestamp: TimeInterval) {
        switch phase {
        case .go:
            let ms = (timestamp - stimulusTime) * 1000
            reactionTimes.append(ms)
            phase = .feedback
            after(Self.feedbackSeconds) { [weak self] in self?.next() }
        case .waiting:
            falseStarts += 1
            phase = .falseStart
            pending?.cancel()
            after(Self.feedbackSeconds) { [weak self] in self?.next() }
        default:
            break
        }
    }

    private func next() {
        progressTick = CACurrentMediaTime()
        if progressTick - startTime >= durationSec { finish() } else { scheduleStimulus() }
    }

    private func scheduleStimulus() {
        phase = .waiting
        after(Double.random(in: Self.isiRange)) { [weak self] in
            guard let self, self.phase == .waiting else { return }
            self.stimulusTime = CACurrentMediaTime()
            self.phase = .go
            // Unanswered for 30 s: count as a lapse of 30 s and go on.
            self.after(30) { [weak self] in
                guard let self, self.phase == .go else { return }
                self.respond(at: self.stimulusTime + 30)
            }
        }
    }

    private func after(_ seconds: Double, _ body: @escaping @MainActor () -> Void) {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            body()
        }
    }

    private func finish() {
        pending?.cancel()
        removeMonitor()
        phase = .done
        result = PVTScoring.score(reactionTimesMs: reactionTimes, falseStarts: falseStarts,
                                  durationSec: CACurrentMediaTime() - startTime)
    }

    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            guard let self, self.isRunning else { return event }
            let isSpace = event.type == .keyDown && event.keyCode == 49 && !event.isARepeat
            let isClick = event.type == .leftMouseDown && event.window?.title == "Reaction check"
            guard isSpace || isClick else { return event }
            self.respond(at: event.timestamp)
            return nil
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
