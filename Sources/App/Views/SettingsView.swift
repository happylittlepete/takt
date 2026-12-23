import SwiftUI

/// Small settings window. Sensors, camera and data live in the companion's
/// "Sensors & Privacy" section.
struct SettingsView: View {
    var body: some View {
        TabView {
            CaptureSettings().tabItem { Label("Logging", systemImage: "square.and.pencil") }
            ReminderSettings().tabItem { Label("Reminders", systemImage: "bell") }
        }
        .frame(width: 520, height: 440)
    }
}

private struct CaptureSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                StarterListEditor()
            } header: {
                Text("Your usual start")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Logged together with one click. Coffee, tea, L-theanine, a walk: anything can be a starter.")
                    if let current = RoutineBuilder.build(starters: model.starters).last {
                        Text("Current routine: \(current.label). A change becomes a new routine after \(RoutineBuilder.minimumDays) logged days; Takt then finds your beat again.")
                    }
                }
            }
            Section {
                Toggle("Shortcut \(HotKey.displayString) for quick logging", isOn: $model.hotKeyEnabled)
            } footer: {
                Text("Opens a small panel from anywhere. The system tells Takt about this one key combination only.")
            }
            Section {
                OpenAtLoginToggle()
            } footer: {
                Text("The sensor agent records either way. Takt has to be open to save the windows, ask you and warn you.")
            }
            Section {
                Toggle("Show the squirrel (health check) in the menu bar", isOn: $model.showSquirrel)
            } footer: {
                Text("The Takt icon shows what is on: one tick each for keyboard, pointer, app switches and camera, the last one for Takt recording.")
            }
            Section("Shortcuts") {
                Text("The Shortcuts app offers “Log Starter”, “Log Event”, “Switch Camera” and “Pause Capture”. Local, no network.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("About") {
                LabeledContent("Version", value: Config.version)
                Button("Check for updates…") { NSWorkspace.shared.open(Config.releasesURL) }
            }
        }
        .formStyle(.grouped)
        .task { if !model.isDemo { model.loginItem.refresh() } }
    }
}

private struct ReminderSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Morning check") {
                Toggle("Notification to log your starter and sleep", isOn: $model.morningEnabled)
                if model.morningEnabled {
                    Stepper("At \(String(format: "%02d:%02d", model.morningHour, model.morningMinute))",
                            onIncrement: { shift(15) }, onDecrement: { shift(-15) })
                }
            }
            Section {
                Toggle("Ask “How did today start?” if nothing is logged", isOn: $model.noonCheckEnabled)
                if model.noonCheckEnabled {
                    Stepper("From \(String(format: "%02d:00", model.noonHour))", value: $model.noonHour, in: 9...16)
                }
            } header: {
                Text("Midday question")
            }
            Section("Calm by default") {
                Toggle("Offer a 1-minute reaction check after a starter or “Feeling it fade”", isOn: $model.offerReactionChecks)
                Toggle("Weekly review on Sunday evening", isOn: $model.weeklyReviewEnabled)
                if model.quietRunStart != nil {
                    Toggle("Show curves during the quiet run", isOn: $model.revealCurves)
                }
            }
            Section {
                Toggle("Tell me when Takt cannot measure", isOn: $model.warningsEnabled)
            } footer: {
                Text("For example when the camera cannot read your eyes for a while, or the sensor agent has stopped. At most once a day for each cause.")
            }
            Section("Focus question at set times") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
                    ForEach(7...22, id: \.self) { hour in
                        Toggle("\(hour):00", isOn: Binding(
                            get: { model.reminderHours.contains(hour) },
                            set: { on in
                                var hours = Set(model.reminderHours)
                                if on { hours.insert(hour) } else { hours.remove(hour) }
                                model.reminderHours = hours.sorted()
                            }))
                        .toggleStyle(.checkbox)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func shift(_ minutes: Int) {
        let total = (model.morningHour * 60 + model.morningMinute + minutes + 24 * 60) % (24 * 60)
        model.morningHour = total / 60
        model.morningMinute = total % 60
    }
}
