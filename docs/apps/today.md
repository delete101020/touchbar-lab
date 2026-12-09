# Today

A short list of what you mean to get done today, always one tap away. Three tasks by
default; tap one to tick it off, hold it to delete it, `+` to add one.

- **Status**: first version written on a feature branch (2026-12-09); builds and its unit
  tests pass. Not yet seen on the physical bar.
- **Code**: a segment inside the ClaudeStatus app
  (`Apps/ClaudeStatus/Sources/ClaudeStatus/Segments/Today/TodaySegment.swift`), the input
  panel shared with [Quick Notes](quick-notes.md)
  (`Apps/ClaudeStatus/Sources/ClaudeStatus/QuickInputPanel.swift`), pure logic in the
  `NotesCore` library target (`TodayList.swift`, `TodayStore.swift`). Debug commands:
  `fake-event segment today …`.
- **Hotkey**: none by default; set one in the config to add a task from the keyboard.

## How it works

- **Launcher**: a checklist icon with `done/total` (green when everything is done; icon
  only while the list is empty). Tap opens the mode.
- **Mode**: `‹`, the `done/total` count, one button per task, and `+` while the list has
  room. Tap a task: done (check mark, dimmed, struck through) or back to open. Hold it
  (0.5 s): deleted. `+` opens the floating input; Return adds, Esc cancels.
- **New day**: done tasks are dropped; open tasks carry over (or are dropped too with
  `carryOver: false`). The check runs at launch, when the system reports a day change,
  when the mode opens, and before every change.
- Stored in `~/Library/Application Support/ClaudeStatus/today.json`, owner-only (0600),
  written to a temp file and renamed over. An unreadable file is logged and replaced by an
  empty list on the next change.

## Config

`segments.today` in `config.json` (see [daily-use.md](../daily-use.md)):

```jsonc
"today": {
  "enabled": true,
  "maxTasks": 3,        // 1 … 6; lowering it never deletes tasks, it only hides +
  "carryOver": true,    // keep open tasks on a new day
  "hotkey": "none"      // e.g. "ctrl+alt+cmd+T": opens the mode and the input
}
```

## Debug commands (`--debug` only)

Under `--debug` the list is `today-debug.json`, in `--debug-today-dir DIR` if given,
otherwise in the support dir (`CLAUDE_STATUS_DIR` moves it).

```bash
S=Apps/ClaudeStatus/scripts/fake-event
.build/debug/ClaudeStatus --debug --debug-today-dir /tmp/today-test &
$S segment today add "write the report"    # same path as Return in the panel
$S segment today show
$S segment today toggle t0                 # tap (through the on-bar view when shown)
$S segment today delete t1                 # long-press
$S segment today day-offset 1              # pretend it is tomorrow: rollover
$S segment today new                       # opens the real input panel (activates the app)
$S segment today submit "typed text"       # commits it, no keystrokes
$S segment today cancel
$S segment today clear
```

The status slice (`snapshot.today`) has the day, counts, `maxTasks`, `full`, `carryOver`
and per task its slot, done flag and length. Task text, the file path and the day offset
appear only under `--debug`.

## Verified

- Clean build; `NotesCore` unit tests pass (add / toggle / delete, the maximum, text
  reduced to one line and cut at 200 characters, rollover with and without carry-over on
  an injected clock, JSON round trip, rejecting bad files, 0600 file in a 0700 directory,
  no temp files left behind, a failed save reported rather than crashing). Tests write
  only to temporary directories.

## Not yet verified on the physical bar

- The launcher and mode rendering (strikethrough and dimming on the bar,
  `screencapture -b`), and the "All done for today" / "Task deleted" flashes.
- Tap vs long-press on a task under a finger, and scrolling with six tasks.
- The input panel taking keystrokes after a Touch Bar tap or a hotkey, and focus
  returning to the previous app.
- A permission request arriving while the input panel is open (it should take over the
  bar and accept Allow / Deny).
- The rollover at a real midnight (only tested with the injected clock and `day-offset`).

## Design decisions

| Decision | Why |
|---|---|
| A hard, small maximum (3 by default, 6 at most) | It is a focus list, not a to-do app; six 30 pt buttons is about what fits next to the controls. |
| Long-press deletes, no confirmation | Tap is the frequent action and must not be slowed down; a deleted task costs one retype. |
| Done tasks dropped on a new day | Yesterday's ticks are noise; open tasks carry over so nothing is silently lost. |
| JSON in the support dir, not in the notes folder | It is app state, not a document; it is rewritten whole on every change. |
| Text never in logs or status | Same rule as the other segments. |

## Known limits

- No reordering and no editing of a task's text (delete and re-add).
- Going back in time (clock change) also counts as a new day.
- Task text on the bar is cut at about 35 characters.
