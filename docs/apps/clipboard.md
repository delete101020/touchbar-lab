# Clipboard

Recent clipboard entries and pinned snippets on the Touch Bar, one tap to paste.
The reference point is Windows' Win+V clipboard history.

- **Status**: first version written on `feat/clipboard` (2026-12-08); not yet
  tried by hand on the physical bar.
- **Code**: a segment inside the ClaudeStatus app
  (`Apps/ClaudeStatus/Sources/ClaudeStatus/Segments/Clipboard/`: `ClipboardSegment.swift`
  for the bar, `ClipboardController.swift` for the pasteboard), with its pure logic in the
  `ClipboardCore` library target. Debug commands: `fake-event clip …`
  (= `fake-event segment clipboard …`).
- **Hotkey**: ⌃⌥⌘V toggles clipboard mode.
- **Transforms**: "paste as …" variants (decode a JWT, convert a timestamp, format
  JSON, …), written on `feat/clipboard-transforms` (2026-12-08); not yet tried by hand.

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

Transforms (same private test pasteboard, a fake unsigned JWT made for the test):

- 61 unit tests pass, including positive and negative cases for every detector.
- Applicable transforms are listed per entry and match the detection rules.
- The `»` marker renders cyan for recognised entries and grey for generic-only
  ones; entries without transforms (images) look as before.
- The transform row opens for recent and pinned entries, and renders on the physical bar.
- Applying a transform puts the result on the pasteboard as the newest entry, leaves
  the original unchanged, shows the "Copied" flash and returns the bar.
- A permission request takes over the bar from the transform row, and the row
  comes back after the request is answered.
- Logs record transform name, kind and lengths only.
- A 60 KB JSON entry takes about 27 ms to analyse once (debug build), then is cached.

## Not yet verified

- The real Cmd+V keystroke after granting Accessibility.
- Long-press and scrolling under a finger.
- Pressing the hotkey, and the Accessibility prompt from the menu bar item.
- Hitting the `»` zone with a finger: it is about 30 pt wide, at the right edge of
  each entry. A touch there opens the row and never pins.
- The `‹` button inside the transform row (back to the list).

## Known limits

- About three recent entries are visible before scrolling once a pin and the
  Clear button are on the bar, fewer than the 6 to 7 originally planned.
- Paste is plain text: formatting from the source is not kept.
- A copied file is stored as its path, so tapping pastes the path, not the file.
- Secrets copied from apps that set no marker (terminal, browser, chat) are
  captured like any other text. Use Clear, or quit the app, after handling them.
- Both the debug binary and the bundled app are ad-hoc signed, so the
  Accessibility grant has to be given again after a rebuild.
- Base64 and URL encode apply to almost any text, so nearly every text entry
  shows the `»` marker (grey when nothing was recognised). Each marker costs about
  30 pt of width.
- A 10-digit number between 2001 and 2099 as a timestamp is offered a date even when
  it is really something else, such as a phone number like 2125551234.
- JWT decoding does not verify the signature.
- Base64 decode can miss short or all-letter encodings (under 24 characters with no
  digit or `+/=-_`). It can also rarely offer to decode text that only happens to be
  valid base64 of readable text.
- Entries over 64 KB get no transforms.

## What it is for

Not search and not an archive; Maccy and Raycast already do that well. The niche
is the last few things copied, plus pinned snippets, always within reach without
a window covering the screen.

## Transforms

"Paste as …" variants of a text entry, each offered only when it applies:

| Transform | Offered when | Result |
|---|---|---|
| Decode JWT | three base64url segments; the header (with `alg`) and the payload decode to JSON objects | pretty-printed header and payload; signature not verified |
| Date (local) / Date (UTC) | 10 digits (seconds) or 13 digits (ms), between 2001 and 2099 | ISO 8601 |
| Epoch seconds | ISO 8601 date-time with an explicit offset | epoch seconds (fraction kept if present) |
| Format JSON / Minify JSON | valid JSON object or array, when the result differs | 2-space indent with key order kept / single line |
| Convert colour | colour entries | hex ↔ `rgb()` |
| Base64 decode | base64 or base64url decoding to readable UTF-8 | decoded text |
| URL decode | contains `%XX` escapes that all decode cleanly | decoded text |
| Base64 encode / URL encode | any text | encoded text |

Each transform is one type in `ClipboardCore/ClipTransforms.swift`, listed in
`ClipTransforms.registry`, with its tests in `TransformTests.swift`.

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
| Transforms open from a `»` zone inside the entry | Long-press already pins. A trailing zone costs about 30 pt, where a separate button would cost about 45 pt. One row per entry keeps every button 30 pt tall. |
| Transform detection is conservative | A wrong offer is worse than a missing one: a date without an offset, a header without `alg`, or base64 that decodes to binary are not offered. |
| Transform results are pasted like any entry | Same Accessibility and copy-only behaviour, and kept in memory only like the rest of the history. |

## Deferred

- More transforms: plain text from rich text, hashes, case conversion.
- Search.
- Sync between machines.

