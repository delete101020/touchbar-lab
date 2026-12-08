# Adding a segment

The Touch Bar shows one system-wide bar at a time, so ClaudeStatus is a **host** and its
features are **segments**: clipboard history, focus sounds, and whatever comes next. This
page is the contract for writing one.

The goal: a new segment is **its own folder plus one registration line**. It never edits a
shared file, so two segments written on two branches don't conflict (beyond two lines added
next to each other in the registry).

## Files a new segment touches

| File | Change |
|---|---|
| `Apps/ClaudeStatus/Sources/ClaudeStatus/Segments/<Name>/…` | New. The segment class and anything only it uses. |
| `Apps/ClaudeStatus/Sources/ClaudeStatus/Segments/SegmentRegistry.swift` | One line: `<Name>Segment.make(env),` |
| `docs/apps/<name>.md` and a row in `docs/README.md` | Optional: the catalogue entry. |
| `Package.swift` | Only if the segment wants its own pure-logic library and unit tests (as `ClipboardCore` / `FocusCore` do). |

Nothing else: not `main.swift`, the menu, the socket protocol, `AppModel`, the status
snapshot, `fake-event`, or TouchBarKit.

## Who owns what

```
TouchBarKit (generic)                         ClaudeStatus (app)
───────────────────────                       ────────────────────────────────────────
BarHost         Control Strip item + sign     main.swift        wiring (model → host)
                present / collapse, placement PermissionPresenter  the permission prompt
                mode stack and precedence                        (BarPreemptor, NOT a segment)
                flashes and their timers      Segments/Sessions  home segment (session pills)
                hot keys, debug routing       Segments/Clipboard ClipboardSegment
BarSegment      the protocol below            Segments/Focus     FocusSegment
HomeSegment     the home bar's content        Segments/Example   ExampleSegment (debug only)
BarPreemptor    content that beats everything Segments/SegmentRegistry.swift
SegmentHost     what a segment may ask for    Segments/SegmentEnvironment.swift
                                                  SegmentEnvironment, ClaudeAware
```

**Precedence**, highest first:

1. The pending **permission request**. It always owns the whole bar. Segments have no
   reference to it: they cannot answer, dismiss, cover or delay it. `ArmedButton`, the
   400 ms arming delay and the Allow / Deny / Terminal paths live in `PermissionPresenter`.
2. The **active segment mode** (at most one; entering another replaces it).
3. The **home bar**: every segment's launcher in registration order, then the session pills.

**Mode stack**: two levels. The base is "home bar up" or "collapsed to the Control Strip",
recorded when the first mode is entered. Leaving a mode returns to that base, even if you
switched between modes in between. Tapping the Control Strip item always goes home.

## The protocol

`BarSegment` (in `Packages/TouchBarKit/Sources/TouchBarKit/BarSegment.swift`). Every member
except `id` has a default, so a segment implements only what it offers.

| Member | What it's for |
|---|---|
| `id` | Lowercase `[a-z0-9-]+`, unique. Debug routing key, status-snapshot key, config key (`segments.<id>`), log prefix. `aggregate`, `sessions`, `permissions`, `debug`, `setup` are reserved. |
| `hasMode`, `modePlacement` | Whether it has a full-bar mode, and where (default `.raw(1)`, the full 1085 pt). |
| `attach(to:)` | Gives you the `SegmentHost`. Keep it `weak`. |
| `configure(_:)` | Your slice of the config file, `segments.<id>`, as a `ConfigSection`. Called before `start()` and on every reload. See *Config* below. |
| `start()` / `stop()` | After the bar is installed / on quit, and when the config disables (`stop`) or re-enables (`start`) your segment, so both must be repeatable. Hot keys are registered right after `start()`. |
| `makeLauncher()` | Your button on the home bar (nil = none). Rebuilt with the home bar. |
| `makeModeView(flash:)` | Your full-bar mode. `flash` is the host's transient message for you, if any. Returning nil sends the bar home rather than leaving it empty. |
| `modeDidBegin()` / `modeDidEnd()` | Reset per-visit state (e.g. a sub-view that was open). |
| `stripIndicator()` | A few characters appended to the Control Strip sign. The slot is ~55 pt; while any segment shows one, the home's session count gives way. |
| `menuItems()` | Your section of the menu bar menu (`ClosureMenuItem`, `.label`, `.submenu` help). |
| `hotKeys` | `SegmentHotKey`s (Carbon, no Accessibility permission). Logged as `<id>: global hotkey … registered`. Read the key from your config (`SegmentHotKey(spec) { … }`); the host re-registers when it changes. |
| `handleDebug(_:)` | Your debug commands. Throw `SegmentError` to report failure. `show` / `hide` are handled by the host. |
| `snapshot(modeShown:)` | Your slice of `status` (any `Encodable`). Appears as `snapshot.<id>`. |

What you can ask the host for (`SegmentHost`): `enterMode`, `exitMode`, `toggleMode`,
`flash(_:in:thenExit:)` (1.2 s, then optionally leave the mode; cancelled by any mode
change), `refreshContent()` (something you show changed), `refreshMode(_:)` (only your
mode's view changed), `refreshStrip()` (only your sign changed; cheap, de-duplicated),
`isPresented`, `canPresent`, `isModeActive`, `log`.

Claude events: adopt `ClaudeAware` (app side) to get `claudeDidChange(ClaudeContext)`
(permission pending, session count) before every bar refresh, and `claudeTurnFinished()`
after a session's Stop event. The context is read-only.

## Config

The user's config file (`config.json`, see [daily-use.md](daily-use.md)) has one object per
segment under `segments`, keyed by your `id`. The host reads `enabled` itself and passes
the rest to `configure(_:)`; you never edit a shared schema or file to add settings.

```swift
func configure(_ config: ConfigSection) {         // import BarConfig
    hotKey = config.hotKey("hotkey", default: try! HotKeySpec.parse("ctrl+alt+cmd+E").get())
    step = config.integer("step", default: 1, in: 1...10)
    tint = config.string("tint", default: "blue", allowed: ["blue", "green"])
}
var hotKeys: [SegmentHotKey] { hotKey.map { [SegmentHotKey($0) { [weak self] in … }] } ?? [] }
```

- Accessors never fail: a missing key gives the default, a wrong type gives the default
  plus a warning, a number outside its range is clamped plus a warning. Every key you read
  is written to the defaults file on first run, and keys nobody reads are logged as unknown.
  Also `bool`, `number`, `numbers(…, count:)` and `section` for nested objects.
- `configure` runs again on every reload (menu or file save). Apply changes live: a
  changed hot key only needs `hotKeys` to return it, the host re-registers.
- `enabled: false` (handled by the host): your mode is left, `stop()` is called, and your
  launcher, strip sign, menu section, hot keys, debug commands and status slice disappear
  until it is re-enabled (`start()` again). Don't keep content the user switched off
  (the clipboard drops its in-memory history).
- If the settings deserve unit tests, put a `struct …Settings { static func read(_:) }` in
  your pure-logic target (as `ClipboardSettings` / `FocusSettings` do) and test it against
  `ConfigDocument.parse(…)`.
- Config never unlocks anything unsafe: no debug commands, no answering permission
  requests, nothing that needs a permission the user hasn't granted.

## Walkthrough: the example segment

`Apps/ClaudeStatus/Sources/ClaudeStatus/Segments/Example/ExampleSegment.swift` is a
counter that uses every hook. It only exists with `--debug --debug-example`, so a normal
run never shows it.

1. **Factory**. `static func make(_ env: SegmentEnvironment) -> ExampleSegment?` decides
   whether the segment exists. Return nil to stay out; read your own flags with
   `env.flag("--…")`, and log when a flag is ignored.
2. **Registration**. One line in `SegmentRegistry.swift`: `ExampleSegment.make(env),`.
   Its position is the launcher's position on the home bar.
3. **Launcher**. `makeLauncher()` returns an "Ex 4" button whose action calls
   `host?.enterMode(self, via: "launcher")`.
4. **Mode**. `makeModeView(flash:)` returns back, a label and "+1". Back calls
   `host?.exitMode(self, via: "back-button")`; the host restores the bar.
5. **Flash**. "+1" calls `host?.flash("Bumped to 5", in: self, thenExit: false)`. The host
   rebuilds your mode with `flash:` set, then clears it after 1.2 s.
6. **Strip, menu, debug, snapshot**. `stripIndicator()` returns `e4` once the counter has
   moved, `menuItems()` adds a label and "Example on Touch Bar", `handleDebug` handles
   `bump [n]` and `reset`, and `snapshot` returns `{count, modeShown}`.

## Rules

- **The permission request is not yours.** Never try to hide, answer or outlast it; you
  have no handle to it, and every host call you make while it is pending leaves it in front.
- **Go through the host for anything bar-level**: modes, flashes, rebuilds, the strip. Don't
  keep timers that change what the bar shows; use `flash`. Your own internal timers (audio
  ramps, polling) are fine.
- **Debug commands only exist with `--debug`.** The host app gates them; still never let a
  debug command do something unsafe (focus refuses `play` without `--debug-silent`).
- **No synthetic keystrokes** in tests, **no audible sound** in tests, and a private
  pasteboard for clipboard tests.
- **Never put user content in logs or the snapshot.** The clipboard segment logs kind and
  length only; previews appear only on the private debug pasteboard.
- **Errors stay inside the segment.** A thrown debug error is reported as `error` in the
  reply; an unknown segment id is ignored; a nil mode view sends the bar home.
- **Keep the strip sign short** (about 3 characters).

## Testing

Build and start with debug commands (add your own flags):

```bash
swift build
.build/debug/ClaudeStatus --debug --debug-example &
S=Apps/ClaudeStatus/scripts/fake-event
$S segment example show                 # host-handled: enter the mode
$S segment example bump 3               # the segment's own command; prints its slice
$S segment example bump --arg k=v       # named args reach SegmentCommand.args
$S segment example hide
$S segment nope show                    # unknown id: "error null", the bar is untouched
$S status                               # every segment's slice, keyed by id
```

`fake-event segment <id> <command> [text] [--target T] [--arg k=v]...` sends one
`debug-segment` socket message and prints `ok`/`error` and the reply's `<id>` slice.
`clip …` and `focus …` are shorthands for `segment clipboard …` and `segment focus …`.

Screenshots: `Apps/ClaudeStatus/scripts/screenshot-scenario <dir> [--replace]` runs a debug
instance through a fixed list of states (sessions, permission, clipboard, focus, …) and
saves a `screencapture -b` PNG and a `status` JSON for each. `compare-screens <a> <b>`
compares two such directories pixel by pixel (masking the frontmost app's part of the bar
and the focus time label) and the JSON with volatile values removed. Run it before and
after a change that should not alter what the bar shows. To cover a new segment, add
states for it to `screenshot-scenario` (that script is shared, so it is the one optional
edit outside your folder).

Unit tests: the host's rules (precedence, return-to-previous, flash timers, debug routing,
config: per-segment slices, enable / disable, hot key re-registration) are covered in `Packages/TouchBarKit/Tests/TouchBarKitTests/BarHostTests.swift` with fake
presenter, strip and clock. Put your segment's pure logic in its own library target if you
want unit tests for it. Run everything with `Apps/ClaudeStatus/scripts/test`.
