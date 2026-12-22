import AppKit

/// Sensor agent entry point. Launched by launchd via SMAppService.agent (KeepAlive
/// restarts it after a crash). No UI, no Dock icon.
@MainActor
final class AgentAppDelegate: NSObject, NSApplicationDelegate {
    private var controller: AgentController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let controller = try AgentController()
            controller.start()
            self.controller = controller
        } catch {
            AgentLog.lifecycle.fault("Agent could not start: \(error.localizedDescription, privacy: .public)")
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutdown()
    }
}

// Only the launchd job may own the Mach service. A copy started by LaunchServices
// (e.g. TCC's "Quit & Reopen" after granting Input Monitoring) cannot publish it, so the
// app could never reach it. Exit; the app's next XPC lookup launches the real job on demand.
let launchdLabel = Config.agentLaunchdPlistName.replacingOccurrences(of: ".plist", with: "")
if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] != launchdLabel {
    AgentLog.lifecycle.notice("Not started by launchd; exiting so launchd can start the agent")
    exit(0)
}

let app = NSApplication.shared
let delegate = AgentAppDelegate()
app.delegate = delegate
app.setActivationPolicy(.prohibited)
app.run()
