import AppKit
import SwiftUI

/// Floating panel opened by ⌃⌥E: log without mouse or window switch.
@MainActor
final class QuickEntryPanel {
    static let shared = QuickEntryPanel()
    private var panel: NSPanel?

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 300),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.title = "Takt – Log"
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: QuickEntryView(onDone: { [weak self] in self?.close() })
            .environment(AppModel.shared))
        return panel
    }
}

struct QuickEntryView: View {
    @Environment(AppModel.self) private var model
    var onDone: () -> Void
    @State private var confirmation: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StarterEntry(compact: false) { text in done(text) }
            Divider()
            FocusEntry { text in done(text) }
            Divider()
            HStack {
                WaningButton { text in done(text) }
                Spacer()
                EventQuickMenu { text in done(text) }
            }
            if let confirmation {
                Label(confirmation, systemImage: "checkmark.circle").foregroundStyle(.beat).font(.callout)
            }
            Text("Esc closes · \(HotKey.displayString) opens this panel from anywhere")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(18)
        .padding(.top, 8)
        .frame(width: 380)
        .onExitCommand { onDone() }
    }

    private func done(_ text: String) {
        confirmation = text
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            confirmation = nil
            onDone()
        }
    }
}

// MARK: - Shared entry components (menu bar + quick entry)

struct FocusEntry: View {
    @Environment(AppModel.self) private var model
    var onLogged: (String) -> Void = { _ in }
    @State private var showDetails = false
    @State private var restlessness = 3
    @State private var mood = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Focus right now (1–5)").font(.subheadline.bold())
                Spacer()
                Toggle("Restlessness & mood", isOn: $showDetails).toggleStyle(.checkbox).font(.caption)
            }
            if showDetails {
                HStack {
                    Stepper("Restlessness \(restlessness)", value: $restlessness, in: 1...5)
                    Stepper("Mood \(mood)", value: $mood, in: 1...5)
                }
                .font(.caption)
            }
            HStack {
                ForEach(1...5, id: \.self) { value in
                    Button("\(value)") {
                        model.logSelfReport(focus: value,
                                            restlessness: showDetails ? restlessness : nil,
                                            mood: showDetails ? mood : nil)
                        onLogged("Focus \(value) logged")
                    }
                    .buttonStyle(.bordered)
                    .tint(isRecent(value) ? .accentColor : nil)
                }
            }
        }
    }

    private func isRecent(_ value: Int) -> Bool {
        guard let last = model.lastSelfReport, Date().timeIntervalSince(last.time) < 3600 else { return false }
        return last.focus == value
    }
}

struct WaningButton: View {
    @Environment(AppModel.self) private var model
    var onLogged: (String) -> Void = { _ in }

    var body: some View {
        Button {
            model.logEvent(.waningFelt)
            onLogged("“Feeling it fade” logged")
        } label: {
            Label("Feeling it fade", systemImage: EventKind.waningFelt.symbol)
        }
        .help("Mark the moment you feel it fading. It is the reference point for your steady window.")
    }
}

/// Menu with all other event kinds; kinds with a quantity get a small sheet.
struct EventQuickMenu: View {
    @Environment(AppModel.self) private var model
    var onLogged: (String) -> Void = { _ in }
    @State private var pending: EventKind?
    @State private var quantity = 0.0
    @State private var label = ""

    var body: some View {
        Menu {
            ForEach(EventKind.quickKinds) { kind in
                Button {
                    if kind.unit == nil && kind != .custom {
                        model.logEvent(kind)
                        onLogged("\(kind.label) logged")
                    } else {
                        quantity = kind.defaultQuantity ?? 0
                        label = ""
                        pending = kind
                    }
                } label: {
                    Label(kind.label, systemImage: kind.symbol)
                }
            }
        } label: {
            Label("Event", systemImage: "plus.circle")
        }
        .fixedSize()
        .popover(item: $pending) { kind in
            VStack(alignment: .leading, spacing: 10) {
                Text(kind.label).font(.headline)
                if kind == .custom {
                    TextField("Name", text: $label).frame(width: 200)
                }
                if let unit = kind.unit {
                    HStack {
                        TextField("Amount", value: $quantity, format: .number).frame(width: 70)
                        Text(unit)
                    }
                }
                HStack {
                    Button("Cancel") { pending = nil }
                    Button("Log") {
                        model.logEvent(kind, quantity: kind.unit == nil ? nil : quantity,
                                       label: kind == .custom ? label : nil)
                        pending = nil
                        onLogged("\(kind.label) logged")
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(kind == .custom && label.isEmpty)
                }
            }
            .padding(14)
        }
    }
}
