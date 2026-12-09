# Quick Notes

One line of text, from anywhere, into a daily Markdown file. Tap the launcher (or press
the hotkey), type, press Return; the line is appended as `- HH:mm text` to
`~/Documents/TouchBarNotes/YYYY-MM-DD.md`.

- **Status**: first version written on a feature branch (2026-12-09); builds and its unit
  tests pass. Not yet seen on the physical bar.
- **Code**: a segment inside the ClaudeStatus app
  (`Apps/ClaudeStatus/Sources/ClaudeStatus/Segments/Notes/NotesSegment.swift`), the
  floating input in `Apps/ClaudeStatus/Sources/ClaudeStatus/QuickInputPanel.swift` (shared
  with [Today](today.md)), pure logic in the `NotesCore` library target
  (`NoteFormat.swift`, `NoteFile.swift`, `NotesSettings.swift`). Debug commands:
  `fake-event segment notes …`.
- **Hotkey**: ⌃⌥⌘J opens the note input (press it again to close it).

## How it works

- **Launcher** (icon only): tap opens the input panel; long-press opens notes mode.
- **Input panel**: a small floating field near the top centre of the screen under the
  mouse. Return saves, Esc cancels, clicking elsewhere cancels. Focus goes back to the app
  you were in.
- **Notes mode**: `‹`, **New**, **From clipboard**, today's last notes (newest first,
  scrolls; tap one to copy it to the clipboard), and a button that opens today's file in
  your default Markdown app.
- After a note is saved the bar flashes "Note saved" for 1.2 s, then returns to where it was.

The file:

```markdown
# 2026-12-09

- 09:12 check the staging deploy
- 14:05 idea: show CI state next to the branch name
```

The heading is written once, when the day's file is created. You can edit the file by hand;
the app only ever appends, and keeps your last line intact even if it has no newline.
Lines that are not `- HH:mm text` are ignored when the bar lists recent notes.

## Config

`segments.notes` in `config.json` (see [daily-use.md](../daily-use.md)):

```jsonc
"notes": {
  "enabled": true,
  "hotkey": "ctrl+alt+cmd+J",              // or "none"
  "directory": "~/Documents/TouchBarNotes", // absolute or ~/…; created when the first note is saved
  "recentCount": 8                          // 1 … 30 notes of today shown on the bar
}
```

## Debug commands (`--debug` only)

Under `--debug` notes never go to the configured directory: they go to
`--debug-notes-dir DIR` if given, otherwise to `<support dir>/notes-debug`
(`CLAUDE_STATUS_DIR` moves the support dir). With `--debug-pasteboard` the segment uses
its own private pasteboard.

```bash
S=Apps/ClaudeStatus/scripts/fake-event
.build/debug/ClaudeStatus --debug --debug-pasteboard --debug-notes-dir /tmp/notes-test &
$S segment notes add "first note"                  # same path as Return in the panel
$S segment notes show                              # notes mode
$S segment notes write-clipboard "from the clipboard"
$S segment notes write-clipboard "secret" --arg types=org.nspasteboard.ConcealedType
$S segment notes from-clipboard                    # refused without --debug-pasteboard
$S segment notes tap r0                            # copy the newest note (private pasteboard only)
$S segment notes new                               # opens the real input panel (activates the app)
$S segment notes submit "typed text"               # commits the open panel, no keystrokes
$S segment notes cancel
$S segment notes open                              # dry run: reports, opens nothing
```

The status slice (`snapshot.notes`) has the day's file name, the count, each recent note's
slot, time and length, whether the panel is open and the last action. Note text and the
directory appear only under `--debug`.

## Verified

- Clean build; `NotesCore` unit tests pass (file name and line format, single-line
  reduction, recent-notes parsing, append to an existing file without rewriting it,
  directory 0700 and file 0600 on creation, symlinks refused, the tail-only read of a
  large file, settings defaults, `~` expansion and clamping). Tests write only to
  temporary directories.

## Not yet verified on the physical bar

- The launcher, notes mode and the flash rendering on the bar (`screencapture -b`).
- Tap vs long-press on the launcher under a finger.
- The input panel: that it takes keystrokes right after a Touch Bar tap and after the
  hotkey, that Return / Esc / clicking elsewhere behave, and that focus returns to the
  previous app. The panel is non-modal, so a permission request arriving while it is open
  should still take over the bar and accept Allow / Deny; this has not been tried.
- "From clipboard" with the real clipboard, including a password-manager copy (should be
  skipped).
- Opening today's file in the default Markdown app.
- Pressing ⌃⌥⌘J, and whether another app already holds it.

## Design decisions

| Decision | Why |
|---|---|
| One file per day, plain Markdown | Readable and editable anywhere, greps well, syncs with any folder-sync tool. |
| Append only (`O_APPEND`, one `write`), file created `0600` with `O_EXCL`, symlinks refused | Never rewrites what is already there, even if the user has the file open in an editor; notes stay private. |
| A floating panel for input | The Touch Bar cannot take typed text. The panel is non-modal, so nothing on the bar (permission requests included) waits on it. |
| The panel activates the app only while open | The app is an accessory app (no Dock icon); it must be active for the text field to get keystrokes reliably. It hands focus back to the previous app on close. |
| "From clipboard" only on an explicit tap | The clipboard is never read in the background by this segment. Concealed / transient types (password managers) are skipped before the text is read, as in the clipboard segment. |
| Logs and status hold lengths, never text | Same rule as the clipboard segment. |
| Debug runs never use the configured directory | So tests can't touch `~/Documents`. |

## Known limits

- One line per note: line breaks become spaces, and a note is cut at 2000 characters.
- Notes are listed from the day's file only; yesterday's notes are not on the bar.
- Time stamps use the Mac's current time zone; a note written across midnight goes into
  the file of the day it is saved.
- `~user/…` paths are not expanded.
