import Foundation
import Testing

struct HealthCheckTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func status(_ state: AgentState = .recording, gap: GapReason? = nil, since minutes: Double = 5,
                        permission: Bool = true, sensors: SensorSettings = .all) -> AgentStatus {
        AgentStatus(state: state, gapReason: gap, since: now.addingTimeInterval(-minutes * 60), pendingBatches: 0,
                    inputPermission: permission, cameraEnabled: false, cameraSampling: false, droppedEvents: 0,
                    sensors: sensors, protocolVersion: Config.agentProtocolVersion)
    }

    private func facts(_ change: (inout HealthCheck.Facts) -> Void = { _ in }) -> HealthCheck.Facts {
        var f = HealthCheck.Facts(status: status(), lastWindow: now.addingTimeInterval(-20 * 60),
                                  notificationsAllowed: true)
        change(&f)
        return f
    }

    private func item(_ title: String, _ f: HealthCheck.Facts) throws -> HealthCheck.Item {
        try #require(HealthCheck.evaluate(f, now: now).items.first { $0.title == title })
    }

    @Test func allGood() {
        let check = HealthCheck.evaluate(facts(), now: now)
        #expect(check.state == .ok)
        #expect(check.items.allSatisfy { $0.state == .ok && $0.fix == nil })
    }

    @Test func agentFromBeforeAnUpdateIsRestarted() throws {
        let f = facts { $0.status?.protocolVersion = nil }
        #expect(try item("Sensor agent", f).fix == .restartAgent)
    }

    @Test func cameraLineOnlyWhileSwitchedOn() throws {
        #expect(!HealthCheck.evaluate(facts(), now: now).items.contains { $0.title == "Camera" })
        var on = CameraConfig.default
        on.mode = .sampling
        let running = facts { $0.status?.camera = on }
        #expect(try item("Camera", running).state == .ok)
        let denied = facts { $0.status?.camera = on; $0.status?.cameraProblem = .notAllowed }
        #expect(try item("Camera", denied).fix == .openCamera)
        // Dark room: no measurement, but nothing to repair.
        let dark = facts { $0.status?.camera = on; $0.status?.cameraProblem = .tooDark }
        #expect(HealthCheck.evaluate(dark, now: now).state == .waiting)
    }

    @Test func silentAgentNeedsAttentionEvenWithAnOldStatus() throws {
        let f = facts { $0.agentReachable = false }
        #expect(HealthCheck.evaluate(f, now: now).state == .attention)
        #expect(try item("Sensor agent", f).fix == .openLoginItems)
        // The stale "Recording" must not be shown as fine.
        #expect(try item("Capture", f).state == .waiting)
    }

    @Test func setupStepsComeInOrder() throws {
        let fresh = facts { $0.onboardingDone = false; $0.agentRegistered = false; $0.agentReachable = false }
        #expect(try item("Sensor agent", fresh).fix == .openWelcome)
        let untouched = facts { $0.onboardingDone = false; $0.agentReachable = false; $0.notificationsAllowed = false }
        #expect(HealthCheck.evaluate(untouched, now: now).title == "One thing needs you")
        let unregistered = facts { $0.agentRegistered = false; $0.agentReachable = false }
        #expect(try item("Sensor agent", unregistered).fix == .registerAgent)
    }

    @Test func missingPermissionIsOneProblemNotTwo() {
        let check = HealthCheck.evaluate(
            facts { $0.status = status(.permissionMissing, gap: .permissionMissing, permission: false) }, now: now)
        #expect(check.items.filter { $0.state == .attention }.map(\.fix) == [.requestInputMonitoring])
    }

    @Test func pauseAndShortGapsAreNotProblems() throws {
        let paused = facts { $0.status = status(.paused, gap: .paused) }
        #expect(HealthCheck.evaluate(paused, now: now).state == .waiting)
        #expect(try item("Capture", paused).fix == .resume)
        let password = facts { $0.status = status(.gap, gap: .secureInput, since: 2) }
        #expect(HealthCheck.evaluate(password, now: now).state == .waiting)
    }

    @Test func stuckSecureInputNeedsAttention() throws {
        #expect(try item("Capture", facts { $0.status = status(.gap, gap: .secureInput, since: 45) }).state == .attention)
        // A long lock is just a locked screen.
        #expect(try item("Capture", facts { $0.status = status(.gap, gap: .screenLocked, since: 600) }).state == .waiting)
    }

    @Test func keyboardSensorOffIsMentioned() throws {
        let sensors = SensorSettings(keyboard: false, pointer: true, appSwitches: true)
        #expect(try item("Capture", facts { $0.status = status(sensors: sensors) }).fix == .openSensors)
    }

    @Test func dataLine() throws {
        #expect(try item("Data", facts { $0.databaseOpen = false }).state == .attention)
        #expect(try item("Data", facts { $0.unsavedWindows = 2 }).state == .attention)
        #expect(try item("Data", facts { $0.lastWindow = nil }).state == .waiting)
        #expect(try item("Data", facts { $0.lastWindow = now.addingTimeInterval(-3 * 3600) }).state == .waiting)
    }

    @Test func blockedNotificationsNeedAttention() throws {
        #expect(try item("Check-in reminders", facts { $0.notificationsAllowed = false }).fix == .openNotifications)
        #expect(try item("Check-in reminders", facts { $0.notificationsAllowed = nil }).state == .waiting)
    }
}
