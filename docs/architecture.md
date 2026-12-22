# Architecture and threat model

The goal: no byte leaves the Mac on its own, no key is ever stored, and even a compromised chart view cannot read the keyboard or the camera. macOS enforces this, not a promise.

## Three programs

```mermaid
flowchart LR
  I["⌨️ input events"] --> TAP
  subgraph AG["👂 TaktAgent · Input Monitoring, optional camera"]
    TAP["listen-only event tap"] --> RB["ring buffer<br>time, up or down, category"] --> AGG["15-minute window"] --> OUT[("🔐 outbox")]
  end
  subgraph VI["📷 TaktVision · camera, no files"]
    CAM["frame in memory"] --> GEO["angles, face size, blinks"]
  end
  GEO --> AGG
  subgraph APP["📊 Takt · no system rights"]
    DB[("🔐 database")] --> AN["analysis"] --> UI["charts, log, report"]
  end
  OUT -- "XPC, both sides check<br>the code signature" --> DB
```

| Program | Sandbox | Network | System rights | Files |
| --- | --- | --- | --- | --- |
| `TaktAgent.app` | yes | none | Input Monitoring, camera if switched on | its own container and the shared app group |
| `TaktVision.xpc` | yes, its own | none | camera, through the agent | none |
| `Takt.app` | yes | none | none | the app group with the database; exports through the save panel; one inbox file you choose, read-only |

**Why a separate agent and not only an XPC service?** macOS attributes Input Monitoring to the responsible app. A service inside Takt would share Takt's rights. A login item with its own bundle ID gets its own entry in System Settings, so the main app has no input rights at all.

## Threats and answers

| Threat | Answer |
| --- | --- |
| Takt turns into a keylogger, by intent, bug or dependency | Key codes are reduced to a category in the callback. The event type has no field for them, and a test guards that. No third-party code. |
| Data leaves the Mac | No network entitlement in any program, so the sandbox blocks connections. No web views, maps, analytics or crash reporters. |
| Another program reads the database | Sandbox container, and every row is sealed with AES-GCM. The key is in the Keychain. |
| A bug in the charts opens a path to the keyboard | Capture and analysis are separate processes. Only fixed types cross XPC: windows, status, settings. |
| Passwords | macOS secure input hides password fields from every event tap. Takt records a gap. |
| Camera images | Frames stay in memory and are dropped after analysis. The camera service has no file access. |
| Self-tracking becomes a burden | Four quiet weeks, a weekly review instead of a live score, pause and delete at any time. |

Out of scope: an attacker with administrator rights on the Mac. No app protects against that.

**One limit to know:** some Apple frameworks reach the network through system services, without an entitlement in the app. Takt avoids such frameworks, but the proof is watching the traffic, see the checklist.

## Checklist: prove it yourself

1. `scripts/verify-isolation.sh path/to/Takt.app`: entitlements, sandbox and hardened runtime of all three programs.
2. Run LuLu or Little Snitch for a week: expect zero connection attempts.
3. Console: filter "Sandbox" and "takt" for unexpected denials.
4. Export everything as JSON and read it: only window metrics and what you logged.
5. System Settings › Privacy & Security: only TaktAgent appears under Input Monitoring and Camera.

## Capture

- `CGEvent.tapCreate` with `.listenOnly`. It needs Input Monitoring, not Accessibility, and cannot change or create input.
- Per event: a monotonic timestamp, up or down, one of 8 key categories, built-in or external device.
- The callback only writes into a preallocated ring buffer. Statistics are computed once per window.
- If macOS disables the tap, the agent turns it back on and records a gap. Gaps never count as inactivity.

## From windows to Drift

1. Each feature is compared with your own median and spread, separately per device and kind of app.
2. Your beat comes from the windows 1 to 4 hours after a starter, over the last 14 days, and is rebuilt every night. After a change of routine, only windows of the new routine count.
3. Drift is the weighted sum of deviations in the less steady direction. Weights start equal and adapt to your reaction checks and check-ins once there are enough.
4. The steady window comes with a range from resampling whole days, because windows of one day are not independent.
5. If the fade lines up with the clock rather than the starter, Takt shows no steady window.

## Starters

A starter is a name, an amount with a unit and a time. Names are free text, compared only with each other. Starters within 30 minutes count as one start of the day, and a **routine** is a run of days that start the same way. The code has no knowledge of any substance, with one exception: a starter called "caffeine" in mg also counts towards the day's caffeine.
