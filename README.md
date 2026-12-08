# touchbar-lab

Personal experiments for the MacBook Pro Touch Bar. One root `Package.swift`
(SwiftPM only, so it builds with the Command Line Tools and doesn't need Xcode).

| Path | What |
|---|---|
| `Packages/TouchBarKit` | Reusable, app-agnostic helpers for **system-wide** Touch Bar UI: present/minimize/dismiss a system-modal `NSTouchBar`, a Control Strip item, an `ArmedButton` that ignores taps for a short delay, and `BarHost`, which builds one bar out of pluggable segments (see [docs/adding-a-segment.md](docs/adding-a-segment.md)). Wraps the private AppKit/DFRFoundation APIs (the ones MTMR and Pock use) in `TouchBarPrivate`, a small ObjC target that checks each one at runtime. |
| `Apps/ClaudeStatus` | Shows Claude Code session state on the Touch Bar and lets you answer permission prompts with Allow/Deny. |

## ClaudeStatus

```
Claude Code hook ──stdin JSON──▶ claude-status-hook ──Unix socket (NDJSON)──▶ ClaudeStatus.app ──▶ Touch Bar + menu bar
                 ◀─decision JSON (PermissionRequest only)───────────────────────────────────┘
```

* **Control Strip item**: shows aggregate state for all profiles: `○` no sessions, grey `●` idle, blue `●` working, orange `▲` needs attention, plus a count. Tap it to open the expanded bar.
* **Expanded bar**: one pill per session showing the profile (coloured bar and label), project folder, state and context tokens (read from the session's transcript). Close it with the system ✕.
* **Permission prompt**: appears automatically, covering the Control Strip. It shows the profile badge, project, tool, a truncated summary, `+N` if more requests are queued, and **Terminal** (hand the prompt back to Claude Code), **Deny** and **Allow**. Deny and Allow stay disabled for 400 ms after a request appears.
* **Menu bar item**: state glyph and counts, the session list, Show/Hide panel, each segment's section, a read-only **Setup** section (hooks, Accessibility, signing, launch at login, config), Launch at Login, Reload Config, Open Log, Quit.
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

Runtime files: `~/Library/Application Support/ClaudeStatus/` (`claude-status.sock`, mode 0600 in a 0700 dir, `claude-status.log`, and `config.json`, see [docs/daily-use.md](docs/daily-use.md)).

### Setting up for daily use

One-time steps, in this order. Each script has `--dry-run`; nothing is applied for you.
Details, the config reference and what macOS shows at each step: [docs/daily-use.md](docs/daily-use.md).

1. **Stable signing** (keeps the Accessibility grant across rebuilds):
   `Apps/ClaudeStatus/scripts/setup-signing --dry-run`, then `setup-signing`.
   If macOS asks whether codesign may use the key, enter your login password and click Always Allow.
2. **Build the app**: `Apps/ClaudeStatus/scripts/bundle-app`. It must say `Signing with "ClaudeStatus Local Signing"`.
3. **Start it**: quit any other ClaudeStatus, then `open ~/Applications/ClaudeStatus.app`.
4. **Hooks**: `Apps/ClaudeStatus/scripts/install-hooks --all --dry-run`, then `install-hooks --all` (see below). Start new Claude Code sessions.
5. **Accessibility** (paste on tap): menu bar → *Enable Paste on Tap (Accessibility)…*, then switch ClaudeStatus on in System Settings › Privacy & Security › Accessibility.
6. **Launch at login**: menu bar → *Launch at Login* (fallback: `Apps/ClaudeStatus/scripts/login-agent install --dry-run`, then without).
7. **Check**: the menu's Setup section should read "Setup: all set"; any line that doesn't says what to run or click.

Optional: edit `~/Library/Application Support/ClaudeStatus/config.json` (segments on/off, hot keys, history size, focus ducking and timers, session expiry); saving it reloads. Undo signing with `scripts/remove-signing`.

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
$S segment <id> <command> [text] [--target T] [--arg k=v]  # any segment's debug command, --debug only
$S status                                                   # JSON snapshot
$S stop; $S end
```

### Clipboard history

A second segment of the same app: a multi-slot clipboard history on the Touch Bar.

* **Open it**: the clipboard button at the left of the sessions bar, the global hotkey
  **⌃⌥⌘V** (Carbon `RegisterEventHotKey`, no permission needed; change
  `segments.clipboard.hotkey` in the config file), or the menu bar item *Clipboard History*.
  It uses the wide placement (covers the Control Strip). `‹` goes back; *Clear* empties the
  history (pins are kept).
* **Capture**: the pasteboard's `changeCount` is polled every 0.5 s. The last 25 entries
  (5 images max, 8 MB per image, 512 KB per text) are kept **in memory only**. Re-copying moves an
  entry to the front. The app's own writes carry the type `dev.touchbarlab.ClaudeStatus.clip`
  and are ignored. Kinds: URL, file path, colour (swatch), JSON, shell command, text, image
  (thumbnail).
* **Pins**: long-press an entry to pin or unpin it. Pins are text only, are never evicted, and
  are the only thing written to disk: `~/Library/Application Support/ClaudeStatus/clipboard-pins.json`
  (mode 0600).
* **Paste on tap**: tapping puts the entry on the pasteboard and then sends ⌘V to the
  frontmost app. Sending ⌘V needs the **Accessibility** permission. Without it the entry is
  only copied and the bar briefly shows "Copied — ⌘V to paste". The menu bar item
  *Enable Paste on Tap (Accessibility)…* shows the standard system prompt. Then enable
  ClaudeStatus in System Settings › Privacy & Security › Accessibility.
  **Note:** the debug binary (`.build/debug/ClaudeStatus`) is ad-hoc signed, so every rebuild
  changes its code signature and macOS drops the grant. The bundled app
  (`Apps/ClaudeStatus/scripts/bundle-app` → `~/Applications/ClaudeStatus.app`) is the stable
  option: install it once, grant it, and run that. It is also ad-hoc signed, so re-running
  `bundle-app` needs a re-grant (remove the old entry and add it again). Only signing with a
  real certificate removes that.
* **Transforms ("paste as …")**: an entry with something to offer shows a small `»` at
  its right edge. The `»` is cyan when the entry was recognised (JWT, timestamp, …) and grey
  when only the generic encoders apply. Tap `»` to open a row with the entry and one button
  per transform; each button previews its result. Tap a button to paste the result through
  the same path as a normal tap (⌘V, or "Copied — ⌘V to paste"). The result becomes the
  newest entry and the original is left unchanged. In that row, `‹` returns to the list.
  Entries over 64 KB and images get no transforms. Everything runs locally, and logs record
  only the transform name, kind and lengths.

  | Transform | Offered when |
  |---|---|
  | Decode JWT | three base64url segments; the header and payload decode to JSON objects and the header has `alg`. Output is `{"header": …, "payload": …}`, pretty-printed. **The signature is not verified**: the decoded claims prove nothing about who issued the token. |
  | Date (local) / Date (UTC) | exactly 10 digits (seconds) or 13 digits (ms) between 2001-01-01 and 2099-12-31. Output is ISO 8601. |
  | Epoch seconds | an RFC 3339 date-time with an explicit `Z` or `±hh:mm` offset (a date alone, or a time without an offset, is ambiguous and not offered) |
  | Format JSON / Minify JSON | a valid JSON object or array, when the result differs. Key order and number literals are kept. |
  | Convert colour | colour entries: hex ↔ `rgb()`/`rgba()` |
  | Base64 decode | base64 or base64url, at least 8 characters, containing a digit or one of `+/=-_` (or at least 24 characters), that decodes to readable UTF-8 text |
  | URL decode | contains `%XX` escapes, and all of them decode cleanly |
  | Base64 encode / URL encode | any text (URL encode only when it changes something) |

* **After a paste** the bar returns to where it was (the sessions bar, or collapsed).
  A permission request always pre-empts clipboard mode. Allow/Deny behave exactly as before,
  and clipboard mode comes back after the request is answered.
* **Sensitive content is skipped** when the copying app marks it with
  `org.nspasteboard.ConcealedType` / `TransientType` / `AutoGeneratedType` (nspasteboard.org).
  These app-specific markers are skipped too: `com.agilebits.onepassword`,
  `net.antelle.keeweb`, `de.petermaurer.TransientPasteboardType`, `com.typeit4me.clipping`,
  `Pasteboard generator type`. Markers are checked before any content is read.
  **Limits:** nothing protects a secret copied from an app that sets no marker (a password
  copied from a text file, a terminal, a browser page or a chat). A marker set by an app that
  misuses the convention is also outside our control. A secret that is copied and replaced
  within one poll interval is never seen (which is fine). Clear the history (or quit) after
  handling secrets. Logs record kind and length only, never content.

Testing without touching the real clipboard (`--debug-pasteboard` requires `--debug`). The app
watches a uniquely named private `NSPasteboard`, never sends ⌘V, uses a separate
`clipboard-pins-debug.json`, and includes previews in `status`:

```bash
.build/debug/ClaudeStatus --debug --debug-pasteboard &
S=Apps/ClaudeStatus/scripts/fake-event
$S clip write "fake text"; $S clip write "#ff8800"; $S clip write --image 200
$S clip write "fake secret" --types org.nspasteboard.ConcealedType   # skipped
$S clip show            # also: clip hide, clip clear
$S clip tap r0          # r<i> = recent, p<i> = pin; reply shows pasteboardSlot
$S clip longpress r1    # pin / unpin
$S clip detail r0       # open the transform row; the reply lists transform ids per entry
$S clip transform r0 jwt-decode
```

### Focus sounds

A third segment: generated background noise with its own volume and a focus timer.

* **Open it**: the waveform button on the sessions bar (next to the clipboard button), or the
  menu bar section *Focus Sounds*. Focus mode has back, play/stop, White / Pink / Brown,
  a volume slider, a timer (Off / 25 / 50 / 90 min by default, `timerPresetsMinutes` in the config file) and a draining bar with the time left.
  **⌃⌥⌘N** toggles playback from anywhere (change `segments.focus.hotkey` in the config file).
* **Sound** is generated in-process (AVAudioEngine source node, output only); there are no
  audio files. Start, stop and switch fade, so there are no clicks. The volume is the
  player's own (gain = volume²) and **never changes the system volume**. Volume and the last
  sound are saved to `~/Library/Application Support/ClaudeStatus/focus-prefs.json` (0600).
  Whether it was playing is not saved.
* **Never autoplay**: nothing plays at launch or because of any event. Choosing a timer starts
  playback; when it ends the noise fades out over 5 s and stops.
* **While playing**: the sessions bar button turns green and shows the time left. The
  Control Strip shows `♪` plus minutes left, in place of the session count, because the
  slot is too narrow for both.
* **Claude Code**: while a permission request is pending the noise drops to 25%, and it
  comes back when the queue is empty. When a session finishes its turn (Stop) it dips
  briefly to 30% as a cue. Uses the existing hook events; nothing new is installed.
* **Meetings**: when the default input device is in use by another process (Core Audio
  `kAudioDevicePropertyDeviceIsRunningSomewhere`), playback pauses, and it resumes 4 s after
  the mic is released. Reading that property never opens the microphone and triggers no
  permission prompt. The default input device is followed when it changes. **Limit:** when
  input and output are the same device (most headsets) our own output would look like mic
  use, so detection is off and the status says so. **The timer keeps counting during a
  meeting**; if it runs out, playback does not resume afterwards.
* **Precedence**: stopped by you > paused for meeting > ducked for Claude > normal.

Testing without sound (`--debug-silent` requires `--debug`). The engine runs and levels are
computed, but the output is zeros at volume 0. `focus play`, or a timer that would start
playback, is refused without it. Prefs go to `focus-prefs-debug.json`.

```bash
.build/debug/ClaudeStatus --debug --debug-silent &
S=Apps/ClaudeStatus/scripts/fake-event
$S focus show            # also: focus hide
$S focus play            # also: focus stop
$S focus sound brown     # white | pink | brown
$S focus volume 0.4
$S focus timer 0.1       # minutes (fractions ok) or "off"
$S focus mic on          # simulate a meeting; "off" ends it, "real" returns to Core Audio
$S status                # "focus" section: state, targetGain, currentGain, generatedRMS, outputPeak, …
```
