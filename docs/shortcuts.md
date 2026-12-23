# Log from your iPhone with Shortcuts

Takt has no network access, and it stays that way. To log a starter away from the Mac, an iPhone Shortcut appends one line to a text file in iCloud Drive. Takt reads that one file, read-only, every 15 minutes.

iCloud syncs the file because you chose to put it there. Takt never talks to iCloud or to the phone.

## 1. Create the inbox file

1. On the Mac, create an empty text file, for example `iCloud Drive/Shortcuts/takt-inbox.txt`.
2. Open Takt, go to **Sensors & Privacy → Inbox from your phone** and choose the file.

## 2. Line format

One entry per line, fields separated by commas:

```
time,kind[,amount][,label][,unit]
```

| Kind | Amount | Label | Example |
| --- | --- | --- | --- |
| `starter` | optional | what it was | `2026-12-21T07:42:00+01:00,starter,80,Caffeine` |
| `starter` with a unit | number | what it was | `2026-12-21T07:42:00+01:00,starter,20,Morning walk,min` |
| `nostarter` | | | `2026-12-21T09:00:00+01:00,nostarter` |
| `fade` | | | `2026-12-21T15:10:00+01:00,fade` |
| `sleep` | hours | | `2026-12-21T07:00:00+01:00,sleep,6.5` |
| `caffeine` | mg | | `2026-12-21T10:00:00+01:00,caffeine,80` |
| `checkin` | focus 1 to 5 | | `2026-12-21T16:00:00+01:00,checkin,3` |
| `exercise`, `alcohol`, `meal`, `stress`, `illness` | optional | optional | `2026-12-21T18:30:00+01:00,exercise` |

- Units: `mg` (used when you leave it out), `g`, `ml`, `cup`, `min`, `×`.
- Several starters are several lines with the same time.
- Time is ISO 8601 with a time zone offset.
- Lines starting with `#` are ignored. So are lines older than 14 days.
- A decimal comma works for sleep: `6,5` is 6.5 hours.
- Each line is imported once. Re-reading the file never creates duplicates.

## 3. Shortcut: "Day started"

Good on an NFC tag on the coffee machine, the Lock Screen, the Action button or the Watch.

1. In Shortcuts, create a new shortcut named **Day started**.
2. Add **Current Date**.
3. Add **Format Date**: Date Format *ISO 8601*, Include Time *on*.
4. Add **Text**: `Formatted Date,starter,80,Caffeine` (insert the *Formatted Date* variable, change the amount and name to yours).
5. Add **Append to Text File**: file `Shortcuts/takt-inbox.txt`, *Make New Line* on.
6. Optional, NFC: in **Automation → NFC**, scan the tag and run **Day started**, *Run Immediately* on.

Make a second shortcut **Feeling it fade** the same way with the text `Formatted Date,fade`.

## 4. Automation: last night's sleep from Health

1. In **Automation**, create a **Time of Day** automation for your usual wake-up time, *Run Immediately* on.
2. Add **Find Health Samples** where Type is *Sleep Analysis*, Start Date is in the last 1 day.
3. Add **Calculate Statistics**: *Sum* of the samples' *Duration*, then **Calculate** ÷ 3600 to get hours.
4. Add **Current Date** and **Format Date** (ISO 8601, include time).
5. Add **Text**: `Formatted Date,sleep,Calculation Result`.
6. Add **Append to Text File** as above.

Health data leaves Health only as this one number, into your own file.
