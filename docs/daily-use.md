# Daily use: config, signing, launch at login, setup status

How to run ClaudeStatus as an everyday app rather than a debug build: a config file, a
stable code signature (so macOS keeps the Accessibility grant across rebuilds), starting
at login, and a read-only Setup section that says what is still missing.

Nothing here is applied automatically. Every step that changes your machine is a script
you run (each has `--dry-run`) or a menu item you click.

## The one-time steps, in order

| # | Do | What macOS shows |
|---|---|---|
| 1 | `Apps/ClaudeStatus/scripts/setup-signing --dry-run`, read it, then `setup-signing` | Possibly a login-keychain password prompt (only if the keychain is locked). Possibly, at the probe step, *"codesign wants to sign using key "ClaudeStatus Local Signing" in your keychain"*: enter your login password and click **Always Allow**. |
| 2 | `Apps/ClaudeStatus/scripts/bundle-app` | Nothing, or the same codesign key prompt if you did not click Always Allow. It must print `Signing with "ClaudeStatus Local Signing"`. |
| 3 | Quit any other ClaudeStatus (e.g. a `.build/debug` one), then `open ~/Applications/ClaudeStatus.app` | Nothing (a locally built app has no quarantine flag, so Gatekeeper does not ask). |
| 4 | `Apps/ClaudeStatus/scripts/install-hooks --all --dry-run`, then `install-hooks --all` (or `--config-dir` per profile) | Nothing. Start new Claude Code sessions afterwards. |
| 5 | Menu bar → **Enable Paste on Tap (Accessibility)…** | *"ClaudeStatus would like to control this computer using accessibility features"* → **Open System Settings** → switch **ClaudeStatus** on under Privacy & Security › Accessibility (password or Touch ID). If an older entry for ClaudeStatus is already there from an ad-hoc build, remove it with **−** first. |
| 6 | Menu bar → **Launch at Login** | Expected (not yet observed): ClaudeStatus appears under System Settings › General › Login Items & Extensions. If the menu item then reads "approve in System Settings…", click it and switch ClaudeStatus on there. If it does not work at all, use the LaunchAgent fallback below. |
| 7 | Menu bar → check the **Setup** section says "Setup: all set" (or run `fake-event status` and read `snapshot.setup`) | — |

After that, a rebuild is just step 2 plus quit / reopen; the Accessibility grant should stay
(see *What is and isn't verified* below).

## Config file

`~/Library/Application Support/ClaudeStatus/config.json` (a `--debug` run uses
`config-debug.json` next to it, so tests never touch yours). Created with every default on
first launch if it does not exist; never overwritten after that. Delete it and relaunch to
get a fresh one.

- **Reload**: the menu's **Reload Config**, or just save the file: it is checked every 2 s.
  Hot keys, enabling / disabling a segment and every value below apply without a restart.
- **Invalid file** (bad JSON, top level not an object): one clear log line, the app runs on
  **defaults**, and the menu shows `Config: ERROR, using defaults (…)`. Fix it and save.
- **Out-of-range values** are clamped to the range below; **wrong types** fall back to the
  default. Each is logged as a warning, counted in the menu's Config line.
- **Unknown keys** are ignored and logged (`config: unknown key … (ignored)`): typos show up
  in the log.
- **Open Config File** in the menu opens it in your default editor.

JSON has no comments, so the reference is here:

```jsonc
{
  "version": 1,
  "permission": {
    // Allow/Deny ignore taps for this long after a request appears.
    // 0.4 … 5. Can be raised, never lowered below 0.4.
    "armDelaySeconds": 0.4
  },
  "sessions": {
    "idleExpiryMinutes": 180,    // 5 … 10080: drop a session idle/waiting this long
    "hardExpiryMinutes": 720,    // 5 … 10080, and never below idleExpiryMinutes
    "pruneIntervalSeconds": 15   // 5 … 300: how often sessions are checked
  },
  "segments": {
    "clipboard": {
      "enabled": true,                 // false: no launcher, strip sign, menu, hot key; history dropped
      "hotkey": "ctrl+alt+cmd+V",      // or "none"
      "historySize": 25,               // 1 … 200 recent (unpinned) entries, memory only
      "pollIntervalSeconds": 0.5       // 0.1 … 5
    },
    "focus": {
      "enabled": true,                 // false: stops playback and hides the segment
      "hotkey": "ctrl+alt+cmd+N",      // or "none"
      "duckRatio": 0.25,               // 0 … 0.9 of your level while a permission request waits
      "dipRatio": 0.3,                 // 0 … 0.9 of your level during the "turn finished" cue
      "meetingResumeDelaySeconds": 4,  // 0 … 120 after the microphone stops
      "timerPresetsMinutes": [25, 50, 90]  // 1 … 6 values, each 1 … 600; whole minutes
    },
    "breaks": {
      "enabled": true,                 // false: no launcher, strip sign, menu, sampling
      "breakEnabled": true,            // the break reminder
      "workMinutes": 50,               // 10 … 180 of continuous work before a nudge
      "breakMinutes": 5,               // 1 … 30: an idle gap / lock / sleep this long is a break
      "renudgeMinutes": 10,            // 1 … 60 between two nudges of the same kind
      "waterEnabled": true,            // the water reminder
      "waterIntervalMinutes": 60,      // 15 … 240 of active time between water nudges
      "dailyGoal": 8                   // 1 … 20 glasses, shown as n/goal
    }
  }
}
```

Hot keys are modifiers plus one key joined by `+`: modifiers `ctrl`, `alt` (or `opt`),
`shift`, `cmd`; keys `A`–`Z`, `0`–`9`, `F1`–`F20`, `Space`, `Tab`, `Return`. At least one
of ctrl / alt / cmd is required, so a plain key can never be grabbed system-wide. A hot key
another app already holds is logged as `NOT registered`.

**What config cannot do**, by design: there is no key for debug commands, for answering
permission requests automatically, or for pasting without Accessibility. Such keys would
simply be unknown (ignored and logged). The arming delay has a hard floor of 0.4 s, also
enforced where the delay is used. Ducking and the cue can only lower the sound.

## Stable signing

### Why

macOS privacy grants (TCC: Accessibility here) are recorded against the app's
**designated requirement** (DR), not its path. Apple's TN3127 *Inside Code Signing:
Requirements* explains that macOS records the app's DR in its database of authorized apps
and checks later code against it, and that ad-hoc signed code has a DR "tied to that
specific version of the code", so macOS "can't reliably track the identity of the code".
That is what `bundle-app` produced until now: `codesign -d -r-` on an ad-hoc bundle prints
`designated => cdhash H"…"`, a hash of this exact build. Every rebuild is a new app to TCC
and the Accessibility switch silently stops applying.

Signing every build with the same certificate gives a DR of the form
`identifier "dev.touchbarlab.ClaudeStatus" and certificate … = H"<certificate hash>"`,
which a rebuild still satisfies.

### Is a self-signed certificate enough? Does it need to be trusted?

Apple's *Code Signing Guide* (Procedures, "Obtaining a Signing Identity") describes
creating a self-signed identity with Certificate Assistant ("Self Signed Root", type "Code
Signing") for internal use, and says a self-signed signature lets the user "only verify
that two versions of your application came from the same source", which is exactly what
the grant needs. It also says that, except for an explicit `anchor trusted` requirement,
"the system does not consult its trust settings database when verifying a code
requirement", and that the anchor certificate "does not have to be introduced to the
user's system for validation to succeed". So: self-signed is enough, and it does not need
to be trusted. `setup-signing --trust` exists only as a fallback if `codesign` refuses the
untrusted identity on your machine (the script's probe step tells you).

`man codesign`: the identity must be in a keychain on your search list and is found by a
substring of its common name or by its SHA-1 hash; `-` means ad-hoc, which "identifies
exactly one instance of code".

### What the scripts do

`setup-signing` (`--dry-run` prints every command without running any):

1. Read-only lookup with `security find-identity -p codesigning`; stops if the identity exists.
2. Writes an OpenSSL config (code signing EKU, digital signature key usage, not a CA) to a
   private temp dir.
3. `/usr/bin/openssl req -x509 -newkey rsa:2048 -days 3650 …`: key and self-signed certificate.
4. Packs them as PKCS#12 with a random one-time password.
5. `security import … -k login.keychain-db -T /usr/bin/codesign`: lets codesign use the key
   (this is what avoids most "wants to sign using key" prompts).
6. With `--trust` only: `security add-trusted-cert -r trustRoot -p codeSign` (asks for
   your login password to change Certificate Trust Settings).
7. Signs a scratch copy of `/usr/bin/true` and prints the DR it gets.
8. Deletes the temp dir; the private key then exists only in your keychain.

`remove-signing [--dry-run] [--reset-accessibility]` deletes the identity (certificate,
key and any user trust setting: `security delete-identity -Z <hash> -t`), and optionally
clears the Accessibility entry (`tccutil reset Accessibility dev.touchbarlab.ClaudeStatus`).
`bundle-app` then signs ad-hoc again.

`bundle-app` uses the identity when `security find-identity -p codesigning` lists it
(`CLAUDE_STATUS_SIGN_IDENTITY` overrides the name, `--adhoc` forces ad-hoc), signs the
nested hook binary then the bundle, verifies, and prints the identifier, authority and DR.
Without the identity it prints a NOTE and signs ad-hoc. The bundle has a stable
`CFBundleIdentifier` (`dev.touchbarlab.ClaudeStatus`), `CFBundleShortVersionString`
(`0.2.0`, edit in the script), `CFBundleVersion` = number of commits, and the commit in
`ClaudeStatusGitCommit`.

## Launch at login

The menu's **Launch at Login** uses `SMAppService.mainApp` (macOS 13+), Apple's API "to
configure the main app to launch at login". It acts only when you click it:
`register()` when off, `unregister()` when on, and *open System Settings* while macOS
waits for approval. The check mark always reflects `SMAppService.mainApp.status`
(enabled / requires approval / not registered / not found). When running the bare
`.build` binary the item is disabled with a note: only an app bundle can be a login item.

Apple's documentation describes the states and that `requiresApproval` means "the user
needs to take action in System Preferences" (System Settings › General › Login Items &
Extensions). It does not state signing or location requirements for `mainApp`, so whether
it works for a self-signed app in `~/Applications` is not documented; if it does not work
for you, use the fallback:

```bash
Apps/ClaudeStatus/scripts/login-agent install --dry-run   # prints the plist
Apps/ClaudeStatus/scripts/login-agent install             # ~/Library/LaunchAgents/dev.touchbarlab.ClaudeStatus.plist
Apps/ClaudeStatus/scripts/login-agent status
Apps/ClaudeStatus/scripts/login-agent uninstall [--dry-run]
```

The LaunchAgent runs the bundle's executable at login (`RunAtLoad`, no `KeepAlive`) and
names the app in `AssociatedBundleIdentifiers` so System Settings can show it as
ClaudeStatus. macOS may show a "Background Items Added" notification and lists it under
"Allow in the Background", where it can be switched off. Use either the menu item or the
LaunchAgent, not both; the menu shows "Launch at Login (LaunchAgent)" when the plist exists.

## Setup status

The menu's **Setup** section (read-only) and `snapshot.setup` in `fake-event status`:

- **Hooks**, per discovered profile (`~/.claude` and `~/.claude-*` with a settings.json,
  same discovery as install-hooks): installed / partly / not installed, and whether the
  hook binary they run exists. settings.json files are only read.
- **Accessibility**: allowed or not (`AXIsProcessTrusted`, no prompt).
- **Signing**: stable (with the certificate name), ad-hoc, or "bare build binary".
- **Launch at login**: as above.
- **Config**: loaded (with warning count), defaults (no file), or ERROR.

Every line that is not OK is followed by what to run or click.

## What is and isn't verified

Verified here: config parsing, defaults, clamping, the arm-delay floor, unknown and invalid
input (unit tests and a live debug instance editing its file); segment enable / disable
and hot key changes without a restart; the defaults file; the setup report against the real
profiles (read-only); `setup-signing --dry-run`, `remove-signing --dry-run`,
`login-agent … --dry-run`; `bundle-app` into a scratch directory, ad-hoc path
(`Signature=adhoc`, `designated => cdhash H"…"`, `codesign --verify --strict` passes).

Not verified, because it needs the steps above to be applied: that `codesign` accepts the
untrusted self-signed identity without `--trust`; the exact DR text it produces; that the
Accessibility grant survives a rebuild; which prompts appear exactly; and that
`SMAppService.mainApp` registers a self-signed app in `~/Applications`.
