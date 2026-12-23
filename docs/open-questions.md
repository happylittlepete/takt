# Open questions

Things that only real use can answer. Builds, unit tests and the isolation check pass; these need a person, a Mac and some weeks.

## Platform behaviour

- **Permission attribution.** Does macOS attribute Input Monitoring to TaktAgent and not to Takt? Test: grant it only to the agent; the main app must fail to listen.
- **App Nap.** Does App Nap delay event delivery to the background agent? There is an opt-in switch: `defaults write io.github.happylittlepete.takt.agent disableAppNap -bool YES`.
- **Secure input.** How often does another program's secure input mode cause gaps (password managers are the usual cause)?
- **Device attribution.** Per-event attribution needs `com.apple.security.device.usb` and `.bluetooth` on the agent; without them `IOHIDManagerOpen` fails in the sandbox. Still to check with an external keyboard and a YubiKey plugged in.
- **Input from programs.** Takt drops input that a program sends. Checked on a Mac: events posted by a program carry its process ID. Still to check with a real keyboard, mouse and trackpad: that theirs is always 0. Mouse tools that rewrite scrolling or buttons, and remote control of the Mac, may send yours that way too, so it would be missing. Which common tools do this, and does Universal Control?
- **App switches without input.** A swipe between full-screen apps after 10 s without any other input is taken for a switch by a program. How often does that happen?
- **Permission changes.** The agent checks Input Monitoring again whenever Takt asks for the status. Does macOS tell a running program about a change, or only after a restart?
- **Agent restart.** After an update, Takt restarts an older agent by itself (`Config.agentProtocolVersion`). After rebuilding without raising that number, restart it by hand: `launchctl kickstart -k gui/$(id -u)/io.github.happylittlepete.takt.agent`.

## Camera

- The gaze geometry is tested with synthetic faces and a few still photos, not yet with people at a desk. How often are the eyes readable with glasses, and in evening light?
- Looking up and down is less precise than left and right, because the head pitch from Vision is noisy.
- Call-detection grace (10 s) and the pauses need an hour of camera test operation.

## Does the signal mean anything?

- Does Drift follow the starter time, the reaction check and your own check-ins? The "Does Takt track you?" card answers this per person after about 10 days of check-ins.
- How many days until the end of the steady window is known to ±30 min? The simulator (`Sources/App/Analysis/Simulator.swift`) gives a first estimate; real data decides.
- Days without a starter are valuable for comparison, but only where they happen anyway. Never skip something you rely on just for a comparison.
