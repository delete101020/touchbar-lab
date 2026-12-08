# Clipboard

Recent clipboard entries and pinned snippets on the Touch Bar, one tap to paste.
The reference point is Windows' Win+V clipboard history.

- **Status**: in development on `feat/clipboard`. Nothing on `master` yet.
- **Code**: a new segment inside the ClaudeStatus app, with its pure logic in a
  `ClipboardCore` library target.

This page records the agreed scope. It will be updated with verified results
once the first version is merged.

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

## Open questions

- Default global hotkey.
- Whether the Accessibility grant survives rebuilds in practice; an ad-hoc-signed
  debug binary is expected to lose it, the bundled app should not.
