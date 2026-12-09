# Window Snapping

Snap the frontmost app's focused window from the Touch Bar: left or right half,
maximize, centre, the four quarters, the next display, and restore (undo the last
move).

- **Status**: first version written on a feature branch (2026-12-09). Builds and
  unit tests pass. Not yet run: no real window has been moved by it, and it has
  not been seen on the physical bar.
- **Code**: a segment inside the ClaudeStatus app
  (`Apps/ClaudeStatus/Sources/ClaudeStatus/Segments/Windows/`: `WindowsSegment.swift`
  for the bar, `WindowController.swift` for the Accessibility calls), with its pure
  geometry in the `WindowCore` library target. Segment id `windows`. Debug commands:
  `fake-event segment windows …`.
- **Hotkey**: none by default. Set `segments.windows.hotkey` to get one that toggles
  the windows bar.
- **Needs**: Accessibility permission for ClaudeStatus (the same one the clipboard
  uses for paste on tap).

## Using it

The home bar has a small window icon (orange while Accessibility is missing). It
opens the windows bar:

| Button | Does |
|---|---|
| ◧ ◨ | Left half, right half |
| ▭ | Maximize to the visible frame (menu bar and Dock stay visible). Not native full screen. |
| ⊡ | Centre, keeping the size (shrunk only if it does not fit) |
| ◰ ◳ ◱ ◲ | Top-left, top-right, bottom-left, bottom-right quarter |
| Displays | Next display, keeping the relative place and size (a left half stays a left half). Only shown with more than one screen. |
| ↶ | Restore: put the window back where it was before its last move |

The bar stays open after a tap and briefly shows what happened ("Left half",
"No focused window", "Window is full screen", …), so several moves can follow each
other. Back returns home.

Without Accessibility the windows bar shows only a hint, and the menu section
explains what to turn on, with an "Open Accessibility Settings…" item. Nothing
asks for the permission by itself.

## Config

`segments.windows` in `config.json`:

| Key | Default | |
|---|---|---|
| `enabled` | `true` | Read by the host, as for every segment. |
| `gapPoints` | `0` | Space between windows and screen edges, and between two tiles. Clamped to 0…32. |
| `hotkey` | `"none"` | For example `"ctrl+alt+cmd+W"`. Toggles the windows bar. |

## Debug

With `--debug`:

```bash
S=Apps/ClaudeStatus/scripts/fake-event
$S segment windows show
$S segment windows dry-run left --arg frame=100,100,800,600   # no Accessibility needed
$S segment windows dry-run next-display                        # reads the focused window
$S segment windows move maximize                               # really moves it
$S segment windows hide
```

Actions: `left`, `right`, `maximize`, `center`, `top-left`, `top-right`,
`bottom-left`, `bottom-right`, `next-display`, `restore`.

`dry-run` computes the target and puts it in the status slice as `lastDryRun`
(`window`, `windowSource`, `target`, `screenCount`, `gapPoints`). Nothing moves.
`frame` is an AX rect, `x,y,w,h` from the top-left of the main screen. Without it, the
focused window's frame is read, which needs Accessibility.

The status slice `snapshot.windows` also has `trusted`, `screenCount`, the offered
`actions`, `restorable` (windows with a remembered frame), and `lastAction` (action,
ok, message, `from`, `target`, and the frame the app `actual`ly accepted). It holds
no window titles and no app names.

## Verified

- Clean build. All unit tests pass (176, 25 of them in WindowCore): the coordinate
  flip, every action's rect on a 1440×900 screen with a menu bar, odd sizes split
  without overlap or a gap, gaps, centre on a too-large window, picking the screen
  a window mostly covers, a window lost off-screen, a screen above the main one
  (negative AX y), next display in left-to-right order with the list in either
  order, the restore history, and the settings (defaults, clamping, bad values).

## Not yet verified on the physical bar

- The launcher and the windows bar on the Touch Bar: icon rendering, the width of
  the buttons, the orange untrusted icon and the hint text.
- **That the frontmost app is still the user's app when a bar button is tapped.**
  The code assumes the accessory app is never activated by the Touch Bar, the
  hot key or its menu, and refuses to act on its own process if that is ever wrong
  ("Not moving ClaudeStatus itself").
- Real moves in real apps: Finder, Safari, Terminal (which sizes in character cells),
  an Electron app (the `AXEnhancedUserInterface` toggle), and an app with a minimum
  window size.
- A second display: next display, the coordinate flip with a screen to the left of
  or above the main one, and the bar refreshing when a screen is plugged in.
- Restore after each kind of move, and on a window that was moved by hand since.
- The windows bar while a permission request arrives (it must stay in front, as with
  every segment).
- The `hotkey` option, and the "Open Accessibility Settings…" menu item.

## Known limits

- Only the focused window of the frontmost app. No window picker.
- Native full-screen and minimized windows are refused, not resized.
- Apps decide the final size: a terminal rounds to whole cells, and some apps have a
  minimum size, so a quarter can come out larger than asked. `lastAction.actual`
  shows what the app accepted.
- Restore is one step per window and lasts for the session (at most 64 windows).
  Restore after restore does nothing. Moving a window by hand does not update it.
- Stage Manager and Spaces are not considered.

## Design decisions

| Decision | Why |
|---|---|
| Public Accessibility API only | `AXUIElementCreateApplication` → `kAXFocusedWindowAttribute` → set `kAXPositionAttribute` / `kAXSizeAttribute`. No private window-server calls. |
| Position, size, then position again | An app clamps a new size against the screen edge at the old position; the second position puts it where it belongs. |
| Geometry in `WindowCore`, in AX coordinates | The rects are what the API reads and writes. Screens come in as `NSScreen` reports them (bottom-left origin) and are flipped around the main screen's height, so every case is unit-tested without a display. |
| Whole points; the second half takes the odd point | Two halves or four quarters fill the visible frame exactly, with no overlap and no hairline. |
| Next display keeps the relative place | A left half on the laptop becomes a left half on the external screen. Screens are ordered left to right, because `NSScreen.screens` puts the key screen first and that changes. |
| A move that changes nothing is not remembered | Tapping "left" twice still restores to where the window was before the first tap. |
| `AXEnhancedUserInterface` off during a move | Chromium and Electron apps animate every AX move while it is on, which makes three calls look like a wobble. It is put back right after. |
| 1 s Accessibility timeout | An app that hangs must not freeze the bar (the default is about 6 s). |
| Never the prompting `AXIsProcessTrustedWithOptions` | The permission is the user's choice. The menu explains it and opens the Settings pane on request. |
| Icon-only launcher, no strip sign | The home bar is shared by every segment's launcher and the session pills. There is no state worth showing in the Control Strip. |
| No hotkey by default | Global shortcuts for window managers are personal and often already taken. |
| No titles or app names in logs or the snapshot | They are user content. |

## Deferred

- Top and bottom halves, thirds.
- A per-app list of exclusions.
- Restore that remembers more than one step.
