import SwiftUI

/// "Your usual start" in one click, plus "−15 / −30 / −60 min". The pencil opens
/// the list, where anything can be a starter.
struct StarterEntry: View {
    @Environment(AppModel.self) private var model
    var compact: Bool
    var onLogged: (String) -> Void = { _ in }
    @State private var editing = false

    private var ready: Bool { model.usualStarters.contains(where: \.isNamed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Starter").font(.subheadline.bold())
                Spacer()
                if let last = model.recentStarters.first {
                    Text("last \(last.time.formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button { editing.toggle() } label: { Image(systemName: editing ? "checkmark" : "pencil") }
                    .buttonStyle(.borderless).help(editing ? "Done" : "Change your usual start")
            }
            if editing {
                StarterListEditor()
            } else if !ready {
                Text("What starts your day? Coffee, tea, L-theanine, a walk, anything.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Choose your starter") { editing = true }
            }
            if ready {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        log(minutesAgo: 0)
                    } label: {
                        Label(model.usualStartersLabel, systemImage: EventKind.starter.symbol)
                            .lineLimit(1).truncationMode(.tail)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(compact ? nil : .defaultAction)
                    .help("Log \(model.usualStartersLabel) now")
                    HStack(spacing: 6) {
                        Text("or earlier (min)").font(.caption).foregroundStyle(.secondary)
                        ForEach([15, 30, 60], id: \.self) { minutes in
                            Button("−\(minutes)") { log(minutesAgo: minutes) }
                                .help("Log it for \(minutes) minutes ago")
                        }
                    }
                }
            }
        }
    }

    private func log(minutesAgo: Int) {
        model.logUsualStarters(time: Date().addingTimeInterval(-Double(minutesAgo) * 60))
        editing = false
        onLogged(minutesAgo == 0 ? "Starter logged" : "Starter logged (\(minutesAgo) min ago)")
    }
}

/// Name, amount and unit per line. Used in the menu bar, the settings and the welcome window.
struct StarterListEditor: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 6) {
            ForEach($model.usualStarters) { $starter in
                HStack(spacing: 6) {
                    TextField("Name", text: $starter.name, prompt: Text("Anything"))
                    TextField("Amount", value: $starter.amount, format: .number)
                        .frame(width: 52).multilineTextAlignment(.trailing)
                    Picker("Unit", selection: $starter.unit) {
                        ForEach(StarterUnit.all, id: \.self) { Text($0) }
                    }
                    .frame(width: 64)
                    Button { model.usualStarters.removeAll { $0.id == starter.id } } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless).help("Remove")
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
            }
            Menu("Add") {
                ForEach(StarterPreset.suggestions) { suggestion in
                    Button(suggestion.name) { add(suggestion) }
                }
                Divider()
                Button("Something else") { add(StarterPreset(name: "", amount: 0)) }
            }
            .fixedSize()
        }
    }

    private func add(_ preset: StarterPreset) {
        var copy = preset
        copy.id = UUID()
        model.usualStarters.append(copy)
    }
}
