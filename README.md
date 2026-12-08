# touchbar-lab

Personal experiments for the MacBook Pro Touch Bar. One root `Package.swift`
(SwiftPM only, so it builds with the Command Line Tools and doesn't need Xcode).

| Path | What |
|---|---|
| `Packages/TouchBarKit` | Reusable, app-agnostic helpers for **system-wide** Touch Bar UI: present/minimize/dismiss a system-modal `NSTouchBar`, a Control Strip item, and an `ArmedButton` that ignores taps for a short delay. Wraps the private AppKit/DFRFoundation APIs (the ones MTMR and Pock use) in `TouchBarPrivate`, a small ObjC target that checks each one at runtime. |
| `Apps/ClaudeStatus` | Shows Claude Code session state on the Touch Bar and lets you answer permission prompts with Allow/Deny. |

## ClaudeStatus

```
Claude Code hook ──stdin JSON──▶ claude-status-hook ──Unix socket (NDJSON)──▶ ClaudeStatus.app ──▶ Touch Bar + menu bar
                 ◀─decision JSON (PermissionRequest only)───────────────────────────────────┘
```

* **Control Strip item**: shows aggregate state for all profiles: `○` no sessions, grey `●` idle, blue `●` working, orange `▲` needs attention, plus a count. Tap it to open the expanded bar.
* **Expanded bar**: one pill per session showing the profile (coloured bar and label), project folder, state and context tokens (read from the session's transcript). Close it with the system ✕.
* **Permission prompt**: appears automatically, covering the Control Strip. It shows the profile badge, project, tool, a truncated summary, `+N` if more requests are queued, and **Terminal** (hand the prompt back to Claude Code), **Deny** and **Allow**. Deny and Allow stay disabled for 400 ms after a request appears.
* **Menu bar item**: state glyph and counts, the session list, Show/Hide panel, Open Log, Quit.
* **Multiple profiles**: one app instance serves every config dir (`~/.claude`, `~/.claude-work`, …). Sessions are keyed by (config dir, session_id).

### Build, test, run

```bash
swift build                                  # debug
Apps/ClaudeStatus/scripts/test               # unit tests (see note below)
.build/debug/ClaudeStatus                    # run in the foreground (logs to stderr too)
Apps/ClaudeStatus/scripts/bundle-app         # release build → ~/Applications/ClaudeStatus.app (LSUIElement)
open ~/Applications/ClaudeStatus.app
```

Note: with only the Command Line Tools installed, a plain `swift test` builds and then silently runs **0** swift-testing tests. Use `scripts/test`, which adds the missing framework search paths.

Runtime files: `~/Library/Application Support/ClaudeStatus/` (`claude-status.sock`, mode 0600 in a 0700 dir, and `claude-status.log`).

### Install the hooks (per profile; nothing is installed automatically)

```bash
cd Apps/ClaudeStatus/scripts
./install-hooks                                   # lists discovered profiles, changes nothing
./install-hooks --all --dry-run                   # show the diff for every profile
./install-hooks --config-dir ~/.claude-work       # one profile (repeatable)
./install-hooks --all                             # all of them
./uninstall-hooks --all [--dry-run]
```

Each `settings.json` gets its own timestamped backup (`settings.json.claude-status-backup-<ts>`). Existing hooks, such as `PreToolUse → rtk hook claude`, are kept. Only entries whose command is `claude-status-hook` are added or removed, and running the script again is a no-op. The hook command is an absolute path. By default the scripts use `~/Applications/ClaudeStatus.app/Contents/MacOS/claude-status-hook` if it exists, otherwise `.build/release/…`; `--hook-path` overrides this. `--permission-timeout N` sets how long the hook waits for a tap (default 30 s). `--no-permission` installs status hooks only.

### Hook behaviour

* Status events (SessionStart, UserPromptSubmit, Pre/PostToolUse, PostToolUseFailure, Notification, Stop, StopFailure, SessionEnd) are fire-and-forget: about 4 ms when the app is running, and immediate `exit 0` when it isn't.
* **PermissionRequest** blocks until you tap. The hook prints a decision **only** when the app sends an explicit `allow`/`deny` for that request id. Timeout, **Terminal**, quitting or crashing the app, or a malformed reply all give `exit 0` with no output, and Claude Code falls back to its normal prompt. Nothing defaults to allow.
* Profile detection uses `CLAUDE_CONFIG_DIR` from the hook's environment, then the `transcript_path` prefix, then `~/.claude`.

### Manual testing

```bash
.build/debug/ClaudeStatus --debug &          # --debug enables the test-only socket commands below
S=Apps/ClaudeStatus/scripts/fake-event
$S start; $S prompt; $S pre Bash "npm test"
$S --config-dir ~/.claude-work --session w1 prompt          # second profile
$S permission Bash "rm -rf build"  &                        # blocks like the real hook
$S answer allow|deny|dismiss                                # --debug only
$S bar show|hide                                            # --debug only
$S status                                                   # JSON snapshot
$S stop; $S end
```
