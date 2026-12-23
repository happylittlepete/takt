import SwiftUI

/// First launch: four steps, each explains before it asks. Nothing is registered
/// or requested before the person has read what it is for.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var step = 0
    @State private var finished = false
    @State private var openAtLogin = true

    private let titles = ["What Takt reads", "The sensor agent", "Input Monitoring", "Your starter and reminders"]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            Group {
                if finished {
                    FinishedStep()
                } else {
                    switch step {
                    case 0: ReadsStep()
                    case 1: AgentStep()
                    case 2: PermissionStep()
                    default: StarterStep(openAtLogin: $openAtLogin)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 400, alignment: .topLeading)
            footer
        }
        .padding(28)
        .frame(width: 560)
        .task {
            // Run a second time, the welcome window shows what you chose before.
            if model.onboardingDone { openAtLogin = model.loginItem.opensAtLogin }
            // Keep the permission state fresh while the window is open.
            while !Task.isCancelled {
                await model.refreshStatus()
                model.loginItem.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            MarkView().frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text("Takt").font(.system(.largeTitle, design: .rounded).bold())
                Text("Reads your rhythm, not your words.").foregroundStyle(.secondary)
            }
            Spacer()
            if !finished {
                VStack(alignment: .trailing, spacing: 4) {
                    TickProgress(value: step + 1, total: titles.count)
                    Text("Step \(step + 1) of \(titles.count): \(titles[step])")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            if !finished, step > 0 {
                Button("Back") { step -= 1 }
            }
            Spacer()
            if finished {
                Button("Close") { dismissWindow(id: WindowID.onboarding) }
                    .keyboardShortcut(.defaultAction)
            } else if step < titles.count - 1 {
                Button("Continue") { step += 1 }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Start the quiet run") {
                    model.finishOnboarding(openAtLogin: openAtLogin)
                    finished = true
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

// MARK: - Steps

private struct ReadsStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Takt measures the timing of your typing and pointer, and compares it with your own steady hours. That is all it reads.")
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 24) {
                column(title: "Reads", symbol: "checkmark.circle", tint: .beat, items: [
                    "When keys go down and up",
                    "Key kind: letter, space, delete, undo …",
                    "Touchpad and mouse: path, clicks, scrolling",
                    "App category: writing, coding …",
                ])
                column(title: "Never reads", symbol: "xmark.circle", tint: .drift, items: [
                    "Which key you pressed",
                    "Text, window titles, URLs",
                    "Passwords (macOS blocks them)",
                    "Camera images (the camera is off until you switch it on)",
                ])
            }
            Text("No part of Takt can reach the network. You can check this any time in Sensors & Privacy.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func column(title: String, symbol: String, tint: Color, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.headline).foregroundStyle(tint)
            ForEach(items, id: \.self) { Text($0).font(.callout) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AgentStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("A small sensor agent runs in the background. It is the only part of Takt allowed to listen to input, and it hands over nothing but 15-minute summaries.")
                .fixedSize(horizontal: false, vertical: true)
            Text("macOS lists it under Login Items, where you can switch it off at any time.")
                .foregroundStyle(.secondary)
            StatusRow(done: model.loginItem.isEnabled,
                      doneText: "Sensor agent allowed",
                      todoText: model.loginItem.needsApproval
                        ? "Waiting for your approval in Login Items"
                        : "Not registered yet")
            HStack {
                Button("Allow the sensor agent") { model.loginItem.register() }
                    .disabled(model.loginItem.isEnabled)
                if model.loginItem.needsApproval {
                    Button("Open Login Items") { model.loginItem.openSystemSettings() }
                }
            }
        }
    }
}

private struct PermissionStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("macOS asks for “Input Monitoring”. Allow it for **TaktAgent**, not for Takt.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Takt itself never gets this permission. That is the point: the app with the charts cannot see your keyboard.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            StatusRow(done: model.status?.inputPermission == true,
                      doneText: "Input Monitoring allowed for TaktAgent",
                      todoText: model.agentReachable ? "Not allowed yet" : "Waiting for the sensor agent to start")
            HStack {
                Button("Ask macOS") { Task { await model.requestInputMonitoring() } }
                    .disabled(!model.agentReachable || model.status?.inputPermission == true)
                Button("Open Input Monitoring settings") { SystemSettingsLinks.openInputMonitoring() }
            }
        }
    }
}

private struct StarterStep: View {
    @Environment(AppModel.self) private var model
    @Binding var openAtLogin: Bool

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            Text("What starts your day? Coffee, tea, L-theanine, a walk, anything. Takt finds your beat from the hours after it, so logging it is the one thing it needs from you.")
                .fixedSize(horizontal: false, vertical: true)
            Form {
                Section("Your usual start") { StarterListEditor() }
                Toggle("Morning reminder to log the starter", isOn: $model.morningEnabled)
                Toggle("Offer a 1-minute reaction check after a starter", isOn: $model.offerReactionChecks)
                Toggle("Weekly review on Sunday evening", isOn: $model.weeklyReviewEnabled)
                Toggle("Open Takt at login", isOn: $openAtLogin)
            }
            .formStyle(.grouped)
            Text("macOS will ask once whether Takt may show notifications.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct FinishedStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Quiet run started", systemImage: "checkmark.circle")
                .font(.title2.bold())
                .foregroundStyle(.beat)
            Text("For the next \(AppModel.quietRunDays) days Takt collects and does not judge. Curves stay hidden, so watching them cannot shape what you log.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Takt needs about 8 windows per keyboard and kind of app to find your beat. Log your starter each morning; press ⌃⌥E from anywhere.")
                .fixedSize(horizontal: false, vertical: true)
            Text("You can show the curves early at any time from the menu bar.")
                .foregroundStyle(.secondary)
        }
    }
}

private struct StatusRow: View {
    let done: Bool
    let doneText: String
    let todoText: String

    var body: some View {
        Label(done ? doneText : todoText, systemImage: done ? "checkmark.circle.fill" : "circle.dashed")
            .foregroundStyle(done ? Color.beat : Color.secondary)
    }
}

/// The Takt mark drawn in SwiftUI (same geometry as docs/brand/takt-icon.svg).
struct MarkView: View {
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height) / 824
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 186 * s, style: .continuous)
                    .fill(Color.ink)
                    .frame(width: 824 * s, height: 824 * s)
                ForEach([107.0, 227, 347, 467], id: \.self) { x in
                    Capsule().fill(Color.paper)
                        .frame(width: 44 * s, height: 340 * s)
                        .offset(x: x * s, y: 242 * s)
                }
                Capsule().fill(Color(red: 0xE9 / 255, green: 0xA2 / 255, blue: 0x3B / 255))
                    .frame(width: 44 * s, height: 340 * s)
                    .offset(x: 673 * s, y: 242 * s)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
