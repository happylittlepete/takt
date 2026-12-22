import SwiftUI

/// The panel behind the squirrel: five lines, each with at most one button.
/// Opening it runs the check.
struct HealthView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HealthPanel(health: model.health, checkedAt: model.healthCheckedAt, isChecking: model.isCheckingHealth,
                    recheck: { Task { await model.checkHealth() } }, fix: fix)
            .onAppear { Task { await model.checkHealth() } }
    }

    private func fix(_ fix: HealthCheck.Fix) {
        switch fix {
        case .openWelcome: NotificationCenter.default.post(name: .taktOpen, object: "welcome")
        case .registerAgent:
            model.loginItem.register()
            if model.loginItem.needsApproval { model.loginItem.openSystemSettings() }
        case .openLoginItems: model.loginItem.openSystemSettings()
        case .requestInputMonitoring: Task { await model.requestInputMonitoring() }
        case .resume: Task { await model.setPaused(false) }
        case .openSensors: NotificationCenter.default.post(name: .taktOpen, object: "sensors")
        case .openNotifications: SystemSettingsLinks.openNotifications()
        }
    }
}

/// Layout only, without the model.
struct HealthPanel: View {
    let health: HealthCheck
    var checkedAt: Date?
    var isChecking = false
    var recheck: () -> Void = {}
    var fix: (HealthCheck.Fix) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(nsImage: health.state == .attention ? SquirrelGlyph.attention : SquirrelGlyph.normal)
                    .resizable()
                    .frame(width: 30, height: 30)
                    .accessibilityHidden(true)
                Text(health.title).font(.headline)
            }
            Divider()
            ForEach(health.items) { row($0) }
            Divider()
            HStack {
                Text(footer).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Check again", action: recheck)
                    .controlSize(.small)
                    .disabled(isChecking)
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private var footer: String {
        if isChecking { return "Checking…" }
        return checkedAt.map { "Checked \($0.formatted(date: .omitted, time: .standard))" } ?? "Not checked yet"
    }

    private func row(_ item: HealthCheck.Item) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol(item.state))
                .foregroundStyle(tint(item.state))
                .frame(width: 16)
                .accessibilityLabel(stateLabel(item.state))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let fix = item.fix {
                    Button(fix.label) { self.fix(fix) }
                        .controlSize(.small)
                        .padding(.top, 2)
                }
            }
        }
    }

    private func symbol(_ state: HealthCheck.State) -> String {
        switch state {
        case .ok: "checkmark.circle.fill"
        case .waiting: "minus.circle"
        case .attention: "exclamationmark.circle.fill"
        }
    }

    private func tint(_ state: HealthCheck.State) -> Color {
        switch state {
        case .ok: .beat
        case .waiting: .secondary
        case .attention: .drift
        }
    }

    private func stateLabel(_ state: HealthCheck.State) -> String {
        switch state {
        case .ok: "Running"
        case .waiting: "Waiting"
        case .attention: "Needs attention"
        }
    }
}
