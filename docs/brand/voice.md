# Takt voice and vocabulary

Takt is an instrument, not a coach. It reads the rhythm of your typing, never the content, and shows when you are on your beat and when you drift. Every word in the app, the README and the report follows this page.

## Neutral about what you log

People log all sorts of things, and some of it is nobody's business. So Takt never guesses, and nothing in public suggests, what a person takes or why.

- The word is **starter**: whatever starts the day. Never "dose", "medication", "drug", "therapy" or "condition", in the app, the code, the docs or commit messages.
- Examples are everyday ones: coffee, tea, caffeine, L-theanine, a walk.
- Screenshots come from `--demo` only.
- Notifications can be read by others. They say "How does today start?", never what was logged.

## Vocabulary

| Word | Use |
| --- | --- |
| **Drift** | The number and the chart axis. 0 = on beat. |
| **your beat** | In technical text: "your beat (baseline)". |
| **on beat**, **on-beat range** | The light band in charts is the "on-beat range". |
| **drifting** | Never "bad", "worse", "high", "elevated". |
| **finding your beat** | The learning phase. Progress is shown as ticks filling in. |
| **starter** | "Log starter", "starter at 08:10". Has a name, and an amount if you like. |
| **your usual start** | The list of starters logged with one click. |
| **routine** | A run of days that start the same way. |
| **steady window** | Describes typing, not the starter. |
| **Feeling it fade** | Button and event label. |
| **No starter today** | Event label. |
| **gap** | Gaps never count as inactivity. |
| **reaction check** | "Short check (1 min)", "Full check (3 min)". |
| **slow responses** | Responses over 500 ms. |
| **early press** | Under 100 ms. |
| **check-in** | Focus, restlessness, mood (1–5). Focus: "1 = not at all, 5 = fully there". |
| **sensor agent** | TaktAgent. |
| **corrections** | Deletes, a held delete key, undo. Never "mistakes" or "errors". |
| **looking away** | Head or eyes off the screen. Never "distracted" or "inattentive". |
| **Input Monitoring**, **Login Items** | Apple's names. |
| **tempo** | "Faster is not steadier. Tempo is kept out of Drift." |

### Gap reasons

| Code | Label |
| --- | --- |
| `paused` | Paused |
| `screenLocked` | Screen locked |
| `sleep` | Mac asleep |
| `userSwitched` | Other user signed in |
| `secureInput` | Password field |
| `tapDisabled` | Capture interrupted |
| `permissionMissing` | Permission missing |
| `agentRestart` | Sensor restarted |

### Day types

Steady day, Typical day, Drifting day, Early fade.

### Event kinds

Starter, Feeling it fade, No starter today, Caffeine, Sleep, Exercise, Alcohol (night before), Meal, Meetings, Stress, Illness, Custom event.

## Voice

- Plain, second person ("you"), short sentences. Numbers come with a range.
- Says "unclear" and "not enough days yet" without apology.
- No exclamation marks, no praise, no streaks, no "great job".
- "Correlation, not cause" stays wherever a relationship is shown.
- Never states what a starter does. States what the typing did.
- Calm: no red, no alarms. Red only for the network-entitlement warning and destructive delete.
- English quotation marks (“ ”), 24-hour times from the system formatter, `mg`, `h`, `min`.

## Reference sentences

- Today: "On beat until 14:40, drifting after. 2 gaps (Mac asleep, password field)."
- Privacy: "No part of Takt can reach the network."
- Footer: "A tool for self-observation. No diagnosis, no advice."
- Tempo: "Faster is not steadier. Tempo is kept out of Drift."
- Learning: "Finding your beat: 5 of 8 windows."

## Taglines

- Primary: **Reads your rhythm, not your words.**
- Secondary: Find your beat. See when it drifts.
- Privacy: Built with tact: no key codes, no network, no images.
