# Clipboard

Recent clipboard entries and pinned snippets on the Touch Bar, one tap to paste.
The reference point is Windows' Win+V clipboard history.

- **Status**: first version written on `feat/clipboard` (2026-12-08); not yet
  tried by hand on the physical bar.
- **Code**: a segment inside the ClaudeStatus app (`ClipboardController.swift`),
  with its pure logic in the `ClipboardCore` library target.
- **Hotkey**: ⌃⌥⌘V toggles clipboard mode.

## Verified

All runs used a private test pasteboard with fake content, never the real clipboard.

- Clean build; 40 unit tests pass across ClaudeStatus and ClipboardCore.
- Capture and classification of URL, colour, JSON, shell command, plain text and image.
- Entries carrying a concealed / transient marker are skipped before their
  content is read; the log records kind and length only.
- Pin by long-press, pins persisted with owner-only permissions, Clear keeps pins.
- Tap puts the entry back on the pasteboard and moves it to the front.
- Clipboard mode renders on the physical bar (checked with `screencapture -b`).
- A permission request takes over the bar from clipboard mode.

## Not yet verified

- The real Cmd+V keystroke after granting Accessibility.
- Long-press and scrolling under a finger.
- Pressing the hotkey, and the Accessibility prompt from the menu bar item.

## Known limits

- About three recent entries are visible before scrolling once a pin and the
  Clear button are on the bar, fewer than the 6 to 7 originally planned.
- Paste is plain text: formatting from the source is not kept.
- A copied file is stored as its path, so tapping pastes the path, not the file.
- Secrets copied from apps that set no marker (terminal, browser, chat) are
  captured like any other text. Use Clear, or quit the app, after handling them.
- Both the debug binary and the bundled app are ad-hoc signed, so the
  Accessibility grant has to be given again after a rebuild.

## What it is for

Not search and not an archive; Maccy and Raycast already do that well. The niche
is the last few things copied, plus pinned snippets, always within reach without
a window covering the screen.

## Scope of the first version

- Capture the general pasteboard by polling its change count; keep about 25
  recent entries, de-duplicated, newest first.
- Show the most recent 6 to 7 entries as tappable items with a short preview.
- Tap to paste: put the entry back on the pasteboard and send Cmd+V to the
  frontmost app.
- Pins: long-press to pin or unpin; pins sit in their own group and are not evicted.
- A glyph per content kind: URL, file path, colour code (with a swatch), JSON,
  shell command, plain text, image thumbnail.
- A button on the main bar switches the whole bar to clipboard mode; a global
  hotkey does the same from the keyboard.

## Design decisions

| Decision | Why |
|---|---|
| History is kept in memory only | Clipboards carry passwords and tokens. Nothing unpinned is written to disk, and it is gone on quit. |
| Entries marked concealed or transient are skipped | Password managers flag sensitive copies with the nspasteboard.org types. Manually copied secrets carry no flag, which is why history is not persisted. |
| Only pins are persisted | They are chosen deliberately. Stored with owner-only permissions. |
| Clipboard contents are never logged | Logs record kind and length only. |
| Without Accessibility permission, a tap only copies | Sending Cmd+V needs the permission; the app falls back to "copied, press ⌘V" rather than failing. |
| A permission prompt pre-empts clipboard mode | Same rule as for the sessions bar. |
| A segment of the host app, not a separate app | Only one system-wide bar can show at a time. |

## Deferred

- Paste variants: plain text without formatting, pretty-printed JSON.
- Search.
- Sync between machines.

