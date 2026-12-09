# Break Reminders

Two gentle, silent reminders on the Touch Bar: take a short break after a long
stretch of continuous work, and drink a glass of water now and then. They never
make a sound, never open a window, and step aside for Claude Code permission
requests and for meetings.

- **Status**: first version written in a feature worktree (2026-12-09). Builds
  clean, unit-tested. Not yet run: nothing has been seen on the physical bar.
- **Code**: a segment inside the ClaudeStatus app
  (`Apps/ClaudeStatus/Sources/ClaudeStatus/Segments/Breaks/`: `BreaksSegment.swift`
  for the bar, `BreaksController.swift` for sampling, lock/sleep, microphone and the
  saved count), with all timing logic in the `BreakCore` library target
  (`BreakTracker`, `BreakSettings`, `WaterLogStore`). Debug commands:
  `fake-event segment breaks …`.
- **Segment id**: `breaks` (config key `segments.breaks`).
- **Hotkey**: none.

## What it shows

- **Launcher**: icon only, so seven launchers fit the home bar. A white walking
  figure normally, orange when a break is due, a cyan drop when only water is due,
  grey while paused. A 2 pt line along the bottom fills up towards the next break.
- **Mode**: back; work time since the last break ("Worked 42m · break in 8m") with
  a progress bar; **I took a break**; **Snooze 10 min**; the water count `n/goal`;
  **Drank**; **Pause reminders 1 h** (which becomes "Resume (38m left)").
- **Control Strip sign**: `☕︎` in orange while the break reminder is due, `💧`
  while the water reminder is due. Nothing otherwise.
- **Nudge**: when a reminder becomes due, a short flash ("You've worked 50m — time
  for a short break"). If the bar is collapsed, it pops up in this mode for the
  flash (1.2 s) and collapses again. If this mode is already showing, the flash
  appears in place. If the bar is in use (home bar or another segment's mode) there
  is no pop-up; the launcher colour and the strip sign carry it.
- **Menu**: a status line and the same actions.

## How activity is measured

Every 15 s the app reads `CGEventSource.secondsSinceLastEventType(.combinedSessionState,
kCGAnyInputEventType)`: the number of seconds since the last keyboard, mouse or
trackpad event. That is a single number. It does not reveal what was typed or
clicked, needs no Accessibility or Input Monitoring permission, and installs no
event tap.

| Situation | Effect on work time |
|---|---|
| Active (idle < 1 min) | Accumulates (short pauses for reading count as work). |
| Idle 1 … 5 min | Accumulation pauses. |
| Idle ≥ `breakMinutes` (5) | A break: work time resets to 0, the reminder clears. |
| Screen locked, fast user switch, sleep | Nothing accumulates. If it lasts `breakMinutes` or more, a break. |
| No samples for ≥ `breakMinutes` (lid closed, app suspended) | A break. |

Water time ("presence") accumulates the same way, but a break does not reset it.
Only **Drank** (and local midnight) does.

## Config

`segments.breaks` in the config file (see [daily-use.md](../daily-use.md)). Out-of-range
values are clamped with a warning.

| Key | Default | Range |
|---|---|---|
| `enabled` | `true` | |
| `breakEnabled` | `true` | |
| `workMinutes` | 50 | 10 … 180 |
| `breakMinutes` | 5 | 1 … 30 |
| `renudgeMinutes` | 10 | 1 … 60 |
| `waterEnabled` | `true` | |
| `waterIntervalMinutes` | 60 | 15 … 240 |
| `dailyGoal` | 8 | 1 … 20 |

Today's glass count is saved to `breaks-water.json` in the app support folder (mode
0600; `breaks-water-debug.json` under `--debug`). Nothing else is written.

## Debug commands

With `--debug`, through `Apps/ClaudeStatus/scripts/fake-event segment breaks …`. The
first `sample` or `advance` switches the segment to a **simulated clock**: the real
idle sampler is then ignored, so a state stays put for a screenshot. `real` goes back.

| Command | Does |
|---|---|
| `show` / `hide` | Enter / leave the mode (host). |
| `advance <minutes> [--arg away=1]` | Advance the simulated clock in 15 s samples, active (idle 0) or away (idle grows). `advance 50` makes the break due and nudges. |
| `sample <idleSeconds> [--arg advance=<s>]` | One sample with this idle time, after advancing the clock (default 15 s). |
| `force break` / `force water` | Make that reminder due now (clears pause and spacing) and nudge. |
| `took-break`, `snooze`, `drank`, `pause`, `resume` | The user actions. |
| `glasses <n>` | Set today's count. |
| `away begin` / `away end` | Simulate a lock. |
| `mic on` / `mic off` / `mic real` | Simulate the microphone (meeting). |
| `real` | Back to the real clock and sampler (state kept). |
| `reset` | Fresh state, count 0. |

`status` shows `snapshot.breaks`: `state` (`working`, `idle`, `break-due`, `snoozed`,
`paused`), `workedSeconds`, `presenceSeconds`, `breakDue`, `waterDue`, `deferred`,
`nextBreakNudgeAt` / `…InSeconds`, `nextWaterNudgeAt` / `…InSeconds`, `snoozedUntil`,
`pausedUntil`, `glasses`, `dailyGoal`, `day`, `lastIdleSeconds`, `away`,
`permissionPending`, `inMeeting`, `micSource`, `clock`, `settings`, `lastEvent`,
`lastNudge`, `modeShown`.

## Verified

- Clean build; all unit tests pass (57 of them in BreakCore): accumulation, short
  vs long idle, break detection (idle, sleep gap, lock with and without samples,
  reported once per idle run), snooze, re-nudge spacing, deferral while quiet or
  idle, water by presence (not wall clock), midnight reset with an injected
  calendar, pause / resume, forced nudges, settings defaults and clamping, and the
  0600 store.
- `secondsSinceLastEventType(.combinedSessionState, anyInput)` returns the idle
  time from a plain command-line binary, with no permission prompt.

## Not yet verified

Nothing below has been run in the app.

- The launcher, mode view, strip sign and flash on the physical bar
  (`screencapture -b`), including whether the mode row fits 1085 pt and whether
  `☕︎` / `💧` render well in the Control Strip slot.
- The pop-up nudge when the bar is collapsed (enter mode, flash, collapse), and
  that it never appears over a pending permission request; the deferred nudge
  arriving about 3 s after the request is answered.
- The thin progress line on the launcher, and that taps on it reach the button.
- Lock / unlock (`com.apple.screenIsLocked` / `…Unlocked`), sleep / wake and fast
  user switching notifications in practice.
- Meeting detection with a real call (the microphone monitor is the focus
  segment's, used read-only).
- The count reset at a real local midnight and across a restart.
- Every debug command through `fake-event`.

## Known limits

- **Idle time is per login session, from any input device.** A wiggled mouse or a
  presentation clicker counts as activity; watching a long video without touching
  anything counts as idle (and eventually as a break).
- **Meeting detection** is the focus segment's `MicMonitor` (a second, read-only
  instance): "default input device running somewhere". It inherits its limits
  (headsets that share one input/output device turn it off; dictation and Siri
  count as a meeting). Its log lines are prefixed `focus:` because that class logs
  with a fixed prefix.
- During a meeting or a pending permission request, the strip sign and launcher
  colour still show a due reminder; only the flash is held back.
- The nudge flash lasts the host's 1.2 s. It is a glance, not a dialog; the strip
  sign is what stays.
- A nudge is also held back while the user is idle (≥ 1 min) or the screen is
  locked, so it appears when they are back at the keyboard.
- After **Pause reminders 1 h** ends, a reminder that came due meanwhile nudges at
  once.
- Water time restarts at local midnight together with the count.

## Design decisions

| Decision | Why |
|---|---|
| Idle time only, from `CGEventSource` | The least invasive activity signal on macOS: one number, no permission, no content. |
| Pure state machine (`BreakTracker`) fed `(now, idle)` samples | Every rule is unit-tested with explicit times, without timers or waiting 50 minutes. |
| Short idle (< 1 min) counts as work | Reading, thinking and listening are work; a one-minute stretch is not a break. |
| A break is ≥ `breakMinutes` idle, or lock / sleep that long | Matches what a person would call "I stepped away". |
| Locked time never counts as work | A cat on the keyboard or a bumped mouse during a lock is not work. |
| Water follows presence, not the wall clock | Nobody needs a water reminder for the hour they were out. |
| Re-nudge at most every `renudgeMinutes` | Persistent, but not nagging. |
| A held-back nudge is not consumed | It fires as soon as the permission request is answered (after 3 s) or the meeting ends. |
| Pop up only when the bar is collapsed | Never replaces what the user is doing on the bar (another mode or the home bar). |
| No sound, ever | The focus segment owns sound; a reminder should be ignorable. |
| Count saved as one tiny 0600 JSON | Survives restarts within a day; no history is kept. |

## Deferred

- A per-day history or streaks.
- Different nudge styles (longer flash, strip-only).
- Ignoring idle during full-screen video.
