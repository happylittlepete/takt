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
    CAM["frame in memory"] --> GEO["head and eye angles, face size, blinks"]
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
- Per event: a monotonic timestamp, up or down, one of 9 key categories, built-in or external device.
- The callback only writes into a preallocated ring buffer. Statistics are computed once per window.
- Undo (Command-Z) has its own category. Its key moves between layouts, so the agent looks up that one position and passes it to the callback for comparison.
- Of all repeating keys, only a held delete key counts: it is a long correction. Option-delete counts as a word.
- Scrolling that coasts on after a flick on the trackpad is dropped. That is the hardware, not you.
- Input sent by a program is dropped: an AI agent that controls the desktop, a mouse jiggler, a text expander. macOS stamps such events with the sender's process ID, and hardware events with 0. Only "0 or not" is read; the ID is not stored.
- An app switch counts only if you used the keyboard or pointer in the 10 s before it. Otherwise a program made the switch.
- Paused, locked or asleep, the agent has no timer running at all.
- Finished windows are sealed and wait in the outbox, are handed over in pages of 96, and are deleted only after the app has stored them. A failed write is repeated, an unreadable file is set aside.
- If macOS disables the tap, the agent turns it back on and records a gap. Gaps never count as inactivity.

## Storage

- One SQLite database in the app group. Every row is sealed, what you typed in the settings (usual start, report questions) included.
- One Takt at a time: a second copy finds the lock taken, says so and quits. `--demo` has its own database and writes no settings.
- A backup every night, seven are kept. A new one replaces an old one only when it is complete. If the Mac is never idle at night, Takt runs the nightly jobs itself after 36 hours.
- A damaged database is replaced by the newest backup that opens. A locked one is not damaged, and stays. A database whose key is on another Mac is set aside. Takt tells you in each case and keeps the old file until you delete all data.
- "Delete all data" includes the window being recorded. If the agent does not answer, its data is deleted before anything is fetched from it again.

## From windows to Drift

1. Each feature is compared with your own median and spread, separately per device and kind of app.
2. Your beat comes from the windows 1 to 4 hours after a starter, over the last 14 days, and is rebuilt every night. After a change of routine, only windows of the new routine count.
3. Deviations in the less steady direction are averaged within seven families (typing rhythm, typing pauses, corrections, pointer aim, pointer unrest, switching, looking away), and Drift is the mean over the families. Without that step, five features of typing rhythm would outvote corrections and touchpad. Weights start equal and adapt to your reaction checks and check-ins once there are enough.
4. The steady window comes with a range from resampling whole days, because windows of one day are not independent.
5. If the fade lines up with the clock rather than the starter, Takt shows no steady window.

## Camera

1. Off by default. Off means: the running sample is dropped, the connection to `TaktVision` closed, every request refused.
2. Samples of 20 s to 2 min at 10 frames per second. Each frame becomes head angles, pupil position within the eye, eye opening and face size, and is released.
3. Head and eye angle are added up. A sample is judged at its end against where the screen is: from the calibration (five dots), moved by at most 10° to follow the lid and the chair.
4. The result is coarse: on the screen, or left, right, above or below it. No point on the screen is computed or stored.
5. Looking down for less than 1.5 s is a glance at the keys, not looking away. No face for 5 s is absence, not looking away.
6. Dark frames and frames with a second person of similar size are not judged. If the eyes cannot be read, the head angle alone is used, and those windows are compared only with each other.
7. If three samples in a row, over at least 10 minutes, bring no full measurement (eyes not readable, no face, too dark, no pictures, no answer from the camera service), the agent reports it. Takt shows the cause with a button, and sends one notification per cause and day. Somebody next to you does not count: that sample is thrown away on purpose.
8. One calibration is kept for the built-in display and one with an external display. With an external display that was never calibrated, the camera pauses and Takt says so.
9. No sample starts if you have not used the keyboard or pointer for a minute. Input from a program does not count as you being there.
10. Takt compares how well Drift follows your check-ins with and without the camera, and says so if it does not help.

## Starters

A starter is a name, an amount with a unit and a time. Names are free text, compared only with each other. Starters within 30 minutes count as one start of the day, and a **routine** is a run of days that start the same way. The code has no knowledge of any substance, with one exception: a starter called "caffeine" in mg also counts towards the day's caffeine.
