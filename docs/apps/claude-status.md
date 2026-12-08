# ClaudeStatus

Shows the state of Claude Code sessions on the Touch Bar, system-wide, and lets
permission prompts be answered by tapping Allow or Deny.

- **Status**: built, on `master` since commit `5019524` (2026-12-08).
- **Code**: `Apps/ClaudeStatus`, on top of `Packages/TouchBarKit`.
- **Usage**: see the [root README](../../README.md#claudestatus).

## Current state

The app runs and renders on the physical Touch Bar. It has only been driven by
synthetic hook events. **The hooks are not installed in any Claude Code profile**,
so it does not yet see real sessions. Installing them is a deliberate, per-profile
step (`scripts/install-hooks`).

## How it works

```
Claude Code hook → claude-status-hook → Unix socket → ClaudeStatus app → Touch Bar
```

- A Control Strip item shows aggregate state and a count; tapping it opens the bar.
- The bar has one pill per session: profile, project folder, state, rough token count.
- A permission request takes over the whole bar with Terminal / Deny / Allow.

## Design decisions

| Decision | Why |
|---|---|
| Hook is a separate small binary talking over a Unix socket | Status events must cost a few milliseconds and must never fail Claude Code. If the app is not running the hook exits 0 at once. |
| The only path to "allow" is a tap on the Allow button | Timeout, dismissal, app crash and malformed replies all produce no output, so Claude Code falls back to its own prompt. |
| Allow / Deny ignore taps for 400 ms after appearing | The Touch Bar is easy to brush by accident. |
| Sessions are keyed by (config dir, session id) | Three profiles (`~/.claude`, `~/.claude-personal`, `~/.claude-work`) across two accounts share one app; ids must not collide. |
| Profile comes from `CLAUDE_CONFIG_DIR`, then the transcript path | The default profile runs with the variable unset. |
| Permission prompts cover the Control Strip | The area beside the collapsed Control Strip is only about 700 pt, too narrow for the summary plus three buttons. |
| 30 s wait, plus a Terminal button | The hooks reference does not say whether the terminal prompt is shown while a PermissionRequest hook is still waiting. If it is not, an unanswered Touch Bar prompt delays the terminal by the timeout. |
| Hooks are installed by an explicit script, per profile, with backup and `--dry-run` | Each profile already has its own hooks that must be preserved. |

## Verified

- Clean build in Swift 6 mode; 22 unit tests pass (`Apps/ClaudeStatus/scripts/test`).
- All private Touch Bar APIs resolve on macOS 15.8.3.
- Control Strip item, session pills and permission bar render correctly on the
  physical bar (checked with `screencapture -b`).
- Three profiles shown as separate sessions, including identical session ids.
- Unanswered permission request: hook exits 0 with empty output.
- Debug-only socket commands are ignored unless the app is started with `--debug`.
- `install-hooks` / `uninstall-hooks` against copies of the three real settings
  files: existing hooks kept, re-run is a no-op, uninstall restores the original.

## Not yet verified

- Physical taps: opening the bar from the Control Strip, Allow / Deny, the 400 ms guard.
- A real Claude Code session end to end.
- Whether the terminal prompt appears while the Touch Bar prompt is waiting. This
  decides whether 30 s is the right timeout.
- Answering in the terminal instead and confirming the bar clears.

## Known limits

- While a permission prompt is showing, brightness and volume are hidden.
- The app cannot detect the system ✕ closing the bar; the menu bar item has
  explicit Show and Hide.
- More than about three sessions scroll horizontally.
- Token counts are an estimate from the last assistant message in the transcript.
- A session that dies without a SessionEnd event is pruned by process id, or after
  3 hours idle if no process id is known.
- Plain `swift test` runs zero tests with Command Line Tools only; use the script.
