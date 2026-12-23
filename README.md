<div align="center">

<img src="docs/brand/takt-icon.svg" alt="" width="96">

# Takt

**Reads your rhythm, not your words.**<br>
A Mac menu bar app that shows when your day is on beat and when it drifts, from the rhythm of your typing and touchpad.<br>
Everything stays on your Mac. 🔒 No network, no key codes, no account.

🍎 macOS 15+ · 🥁 lives in the menu bar · 📴 works offline, always · 📤 full export · 📄 GPL-3.0

[🔒 Privacy](#-private-by-design) · [📤 Your data](#-your-data-is-yours) · [🎬 Scenarios](#-scenarios) · [⚡ Build it](#-build-it) · [🗺️ How it works](#%EF%B8%8F-how-it-works) · [🚧 To do](#-to-do)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/today-dark.png">
  <img src="docs/img/today-light.png" alt="Takt's Today view: Drift over the day, on beat from late morning until 14:30, then drifting" width="900">
</picture>

<sub>All screenshots show the built-in demo: a simulated month, nobody's real data.</sub>

</div>

## 🤔 Why

Some hours your fingers just run. Others are full of small stalls, restarts and tab hopping. You notice it late, and by evening you cannot say when it turned.

Takt can. It learns **your beat** from your own steady hours and shows one number, **Drift**: how far your rhythm is from that beat right now.

- 🌅 **Log what starts your day.** Coffee, tea, L-theanine, a walk, a cold shower, or anything else you type in. One click, several at once.
- 🪟 **See your steady window.** "About 1 to 5 h after your starter, likely ending between 4.5 and 5.5 h." Always with a range.
- 🧪 **Try things.** Early start against late start, short nights against the rest, coffee after 14:00 against none.
- 🤷 **Get an honest answer.** Takt checks itself against a 1-minute reaction check and your own ratings. If it does not track you, it says so.

## 🔒 Private by design

An app that listens to your keyboard has to earn it. So Takt is built so that it *cannot* leak, and so that you can check.

```mermaid
flowchart LR
  K["⌨️ keys and pointer"] --> A
  subgraph MAC["💻 your Mac, no way out"]
    A["👂 TaktAgent<br>keeps timing, drops the key"] -- "📦 15-minute summaries" --> T["📊 Takt<br>charts and log"]
    T <--> D[("🔐 encrypted<br>database")]
  end
  T -- "only when you click Save" --> F["📄 your export"]
  MAC -. "🚫 no network permission" .-x N["☁️ internet"]
```

| 🚫 Takt never | 🔍 How you can check |
|---|---|
| records which key you pressed | The key code becomes one of 9 categories inside the capture callback; the event type has no field for it. [`NoKeyCodeTests`](Tests/NoKeyCodeTests.swift) guards this. |
| reads window titles, URLs or app names | Apps are reduced to 5 coarse categories: [`AppCategoryClassifier`](Sources/Shared/AppCategoryClassifier.swift). |
| goes online | None of the three programs has a network entitlement, so the macOS sandbox blocks connections. Run [`scripts/verify-isolation.sh`](scripts/verify-isolation.sh) `path/to/Takt.app`, or look at **Sensors & Privacy** in the app. |
| sees your passwords | macOS hides password fields from every listener. Takt records a gap. |
| keeps a camera image | The camera is off until you switch it on. Frames stay in the memory of [`TaktVision`](Sources/VisionService), which has no file access and passes on numbers only: head and eye angles, blinks. |
| judges what you log | A starter is a name, an amount and a time. Takt has no list of substances and makes no claims about any of them. |

There is no account, no analytics, no crash reporter and no third-party code. *Check for updates* only opens the Releases page in your browser.

## 📤 Your data is yours

| you want to | where | you get |
|---|---|---|
| 📦 take everything | Sensors & Privacy → **Everything as JSON** | every window, gap, entry, check-in and reaction check, plus your beat and your usual start |
| 🚚 move to another Mac | Sensors & Privacy → **Import a JSON export** | what is missing here is added; importing twice changes nothing |
| 📈 use a spreadsheet | Sensors & Privacy → **Drift as CSV** | the Drift curve of the last 60 days |
| 📄 keep or share a summary | **Report** → Save as PDF | two pages, made on your Mac, with room for your own questions |
| 🧹 keep less | Sensors & Privacy → **Retention** | raw data older than 30, 90, 180 or 365 days is deleted overnight |
| 🗑️ start over | Sensors & Privacy → **Delete all data** | database, backups, windows at the sensor agent and typed-in settings are gone |

> [!NOTE]
> Log, measurements and everything you type in are encrypted on disk (AES-GCM, key in your Keychain). An export is not, once you save it. The key stays on this Mac: a copied database or a migrated Mac cannot open it, so take a JSON export along.

## 🎬 Scenarios

**☕ "Does my coffee do anything?"**<br>
You log caffeine every morning and drink a second one on some afternoons. After a few weeks, *Afternoon coffee vs. none* compares those days, with a range instead of a verdict.

**🍵 "I added L-theanine. Did it change anything?"**<br>
Add it to your usual start. Takt notices the new **routine** on its own, finds your beat again and compares before with after. Sometimes the answer is the one below, and that is worth knowing too:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/experiments-dark.png">
  <img src="docs/img/experiments-light.png" alt="Experiments: caffeine against caffeine plus L-theanine, no clear difference" width="760">
</picture>

**📅 "When should I book the hard work?"**<br>
*Patterns* averages your days. If you are usually on beat from 10 to 14, that is your slot for writing, and 16:00 is for email.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/patterns-dark.png">
  <img src="docs/img/patterns-light.png" alt="Patterns: average Drift by hours since the starter, with the steady window and its range" width="760">
</picture>

**🌙 "Is it the short nights?"**<br>
Log your sleep from the morning notification. *Short nights vs. the rest* does the sorting.

**🕑 "Or is it just the time of day?"**<br>
If your fade comes at 14:00 whenever you started, Takt says that it follows the clock and shows no steady window.

**📱 "I am not at my Mac in the morning."**<br>
An iPhone Shortcut adds a line to a text file you choose, and Takt reads that one file. Takt itself stays offline: [docs/shortcuts.md](docs/shortcuts.md).

## 👀 Look around first

Start Takt with `--demo` (Xcode: *Scheme › Run › Arguments*). It opens with a simulated month in a throwaway database, needs no permissions, and leaves your real data, settings and sensor agent alone. You still have to build it once, see below.

## ⚡ Build it

There is no download yet. You need macOS 15, Xcode 16, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and an Apple developer team for signing.

```sh
git clone https://github.com/happylittlepete/takt.git && cd takt
cp Config/Local.xcconfig.example Config/Local.xcconfig   # put your Team ID in it
xcodegen generate
open Takt.xcodeproj                                      # build and run the Takt scheme
```

Then follow the welcome window:

1. 👋 Read what Takt reads. Nothing is requested before that.
2. 👂 Allow the sensor agent.
3. ⌨️ Give **Input Monitoring** to **TaktAgent**, not to Takt. The app with the charts never gets to see your keyboard.
4. 🌅 Say what usually starts your day.

No developer team? `scripts/build-adhoc.sh` builds, runs the tests and checks the privacy promises. That build is for checking only; macOS will not launch it.

## 🕹️ Daily use

<img align="right" src="docs/img/starter-dark.png" alt="The log panel: caffeine and L-theanine as the usual start, focus from 1 to 5, Feeling it fade" width="300">

| you want to | do |
|---|---|
| 🌅 log your start | one click in the menu bar, or <kbd>⌃</kbd><kbd>⌥</kbd><kbd>E</kbd> from anywhere |
| ✏️ change it | the pencil: any name, any amount, `mg`, `g`, `ml`, `cup`, `min` or `×` |
| 🎯 rate your focus | 1 to 5, when Takt asks or when you feel like it |
| 📉 mark a turn | **Feeling it fade** |
| ⏸️ be left alone | **Pause** for 30 min, 1 h or until tomorrow |
| 🥁 see what is on | the menu bar icon, see below |
| 📷 use the camera | the **Camera** tile in the menu, on and off |
| 🐿️ check that it runs | click the squirrel; a dot means it needs you |

For up to four weeks the curves stay hidden, so that watching them cannot shape what you log. You can reveal them earlier. On Sunday evening you get three sentences about your week.

<br clear="right">

### 🥁 The icon

The Takt mark is a live display. The first four ticks are the sensors, the late fifth one is Takt recording.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/icons-dark.png">
  <img src="docs/img/icons-light.png" alt="Menu bar icon states: all sensors on, camera measuring, camera off, keyboard only, paused, gap, needs you" width="280">
</picture>

A click shows what each sensor is doing, with a tile to switch it on or off, and a button next to anything that needs you.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/menu-dark.png">
  <img src="docs/img/menu-light.png" alt="The menu: recording since 17:51, tiles for keyboard, touchpad, app switches and camera, today's curve and quick logging" width="340">
</picture>

### 🤖 AI agents and other programs

If an AI agent moves your pointer or types for you, Takt ignores it: that is its rhythm, not yours. The same goes for mouse jigglers and text expanders. A Mac that is awake with nobody using it counts as a break.

Some mouse tools for smooth scrolling or extra buttons also send input as a program. Takt cannot see what you do through them.

### 📷 The camera, if you want it

Off by default. Switched on, it takes short samples and measures how often and how long you look away, with head **and** eyes. Calibrate it once with five dots (15 s), and it also works with an external display. It never works out *where* on the screen you look.

In bad light, or with somebody next to you, it reports no measurement instead of a guess. If it cannot read your eyes for a while, Takt tells you once, with the likely cause and a button. It pauses during calls. After about 10 days of check-ins, Takt tells you whether the camera adds anything at all.

## 🗺️ How it works

```mermaid
flowchart TD
  W["📦 every 15 minutes<br>about 50 timing numbers"] --> B["🥁 your beat<br>1 to 4 h after your starter, last 14 days,<br>per keyboard and kind of app"]
  W --> S["📏 distance from your beat<br>only in the less steady direction"]
  B --> S --> FA["⚖️ averaged per family<br>rhythm, pauses, corrections, aim,<br>unrest, switching, looking away"] --> DR["🌊 Drift<br>0 = on beat"]
  DR --> C{"🪞 agrees with your reaction<br>checks and check-ins?"}
  C -- yes --> Y["✅ Takt tracks you"]
  C -- not yet --> U["⏳ unclear, keep logging"]
  C -- no --> N["🙅 Takt does not track you"]
```

| | program | may | may not |
|---|---|---|---|
| 📊 | `Takt.app` | show charts, keep the encrypted database | see input, use the camera, go online |
| 👂 | `TaktAgent.app` | listen to input timing, use the camera if you switch it on | change input, go online |
| 📷 | `TaktVision.xpc` | turn camera frames into head and eye angles, in memory | touch files, go online |

Faster is not steadier: tempo is kept out of Drift. More in [docs/architecture.md](docs/architecture.md).

## ⚖️ What Takt is not

- **Not a medical device.** No diagnosis, no advice on what to take or do.
- **Not proven.** That typing rhythm follows how you start your day is a hypothesis. It borrows from research on reaction times. That is why Takt tests itself on you.
- **Not a productivity score.** Nobody sees it but you.

## 🚧 To do

- [ ] 👁️ Real-world numbers on how well the eye tracking works with glasses
- [ ] 📥 A signed download, so that you do not need Xcode
- [ ] 📊 Real-world answers to the [open questions](docs/open-questions.md)

Version 0.1, experimental, built by one person and shared in case it helps another.

## 📚 More

[Architecture and threat model](docs/architecture.md) · [Roadmap](docs/roadmap.md) · [iPhone Shortcuts](docs/shortcuts.md) · [Open questions](docs/open-questions.md) · [Voice and vocabulary](docs/brand/voice.md) · [Contributing](CONTRIBUTING.md) · [Report a security problem](SECURITY.md)

📄 [GPL-3.0-or-later](LICENSE). Copyright (C) 2026 the Takt authors.
