# Open questions

Things that only real use can answer. Builds, unit tests and the isolation check pass; these need a person, a Mac and some weeks.

## Platform behaviour

- **Permission attribution.** Does macOS attribute Input Monitoring to TaktAgent and not to Takt? Test: grant it only to the agent; the main app must fail to listen.
- **App Nap.** Does App Nap delay event delivery to the background agent? There is an opt-in switch: `defaults write io.github.happylittlepete.takt.agent disableAppNap -bool YES`.
- **Secure input.** How often does another program's secure input mode cause gaps (password managers are the usual cause)?
- **Device attribution.** Per-event attribution needs `com.apple.security.device.usb` and `.bluetooth` on the agent; without them `IOHIDManagerOpen` fails in the sandbox. Still to check with an external keyboard and a YubiKey plugged in.
- **Agent restart.** After rebuilding, restart the agent so new XPC methods exist: `launchctl kickstart -k gui/$(id -u)/io.github.happylittlepete.takt.agent`.

## Camera (Labs)

- Eye tracking is not implemented, see the [roadmap](roadmap.md). Until then: do short samples of the head angle give stable metrics, compared with continuous capture?
- Call-detection grace (10 s) and the external-display pause need an hour of camera test operation.

## Does the signal mean anything?

- Does Drift follow the starter time, the reaction check and your own check-ins? The "Does Takt track you?" card answers this per person after about 10 days of check-ins.
- How many days until the end of the steady window is known to ±30 min? The simulator (`Sources/App/Analysis/Simulator.swift`) gives a first estimate; real data decides.
- Days without a starter are valuable for comparison, but only where they happen anyway. Never skip something you rely on just for a comparison.
