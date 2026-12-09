# touchbar-lab docs

A catalogue of the Touch Bar apps in this repo: what each one does, how far along
it is, and what has and hasn't been checked on real hardware. Build and usage
instructions live in the [root README](../README.md); these pages record status
and decisions.

Target machine: MacBook Pro 13" M2 (Touch Bar 1085×30 pt), macOS 15, Swift
Package Manager with Command Line Tools only.

## Apps

| App | Status | Branch | What it does |
|---|---|---|---|
| [ClaudeStatus](apps/claude-status.md) | Built, on `master`. Not yet connected to real Claude Code sessions (hooks not installed). | `master` | Claude Code session state on the Touch Bar, with Allow / Deny for permission prompts. |
| [Clipboard](apps/clipboard.md) | Built, on `master`. Not yet tried by hand on the physical bar. | `master` | Recent clipboard entries and pinned snippets, one tap to paste. |
| [Focus Sounds](apps/focus-sounds.md) | Built, on `master`. Not yet heard (tested in silent mode only). | `master` | Generated white / pink / brown noise with its own volume and a timer; ducks for Claude Code, pauses for meetings. |
| [Window Snapping](apps/window-snapping.md) | In development. Unit-tested geometry; not yet run on a real window or seen on the physical bar. | feature branch | Halves, quarters, maximize, centre, next display and restore for the focused window. |
| [Quick Notes](apps/quick-notes.md) | In development. Builds, unit tests pass; not yet seen on the physical bar. | feature branch | One line from a floating input into a daily Markdown file; today's last notes on the bar. |
| [Today](apps/today.md) | In development. Builds, unit tests pass; not yet seen on the physical bar. | feature branch | Up to three (configurable to six) tasks for today: tap to tick, hold to delete; open ones carry over. |
| [Break Reminders](apps/break-reminders.md) | In development. Unit-tested; not yet seen on the physical bar. | feature worktree | Silent break and water reminders driven by idle time (no input monitoring); held back during permission requests and meetings. |

Status words used here:

- **Built**: code is merged, builds clean, unit tests pass, and it has been seen rendering on the physical Touch Bar via `screencapture -b`.
- **In development**: being written on a feature branch; nothing on `master` yet.
- **In daily use**: connected to the real thing and used for normal work. Nothing is at this stage yet.

## Shared foundation

`Packages/TouchBarKit` is the app-agnostic layer every app builds on. It wraps the
private AppKit / DFRFoundation APIs for system-wide Touch Bar UI and checks each
one at runtime, so a missing symbol logs a line instead of crashing.

One constraint shapes everything: the Touch Bar shows a single system-wide bar at
a time. Apps therefore do not compete as separate processes. Instead there is one
host app, ClaudeStatus, whose bar is made of **segments**. TouchBarKit's `BarHost`
owns the generic parts: the Control Strip item, presenting and collapsing the bar,
the mode stack and precedence, flashes, hot keys and debug routing. Each segment
(clipboard, focus sounds, …) plugs in through the `BarSegment` protocol with a
launcher, a full-bar mode, a strip sign, a menu section, debug commands and a status
slice. The pending Claude Code permission request is not a segment: it always takes
over the whole bar, and segments cannot reach it.

Adding a segment means adding its own folder and one registration line. See
[Adding a segment](adding-a-segment.md).

## Guides

| Page | What |
|---|---|
| [Daily use](daily-use.md) | The one-time setup steps in order; the config file reference; stable signing (why, and what the scripts do); launch at login; the Setup status section; what is and isn't verified. |
| [Adding a segment](adding-a-segment.md) | The segment contract, including how a segment reads its part of the config. |

## How to add an app to this catalogue

1. Add a page under `docs/apps/` using the same headings as the existing ones:
   what it is, status, design decisions, verified / not verified, known limits.
2. Add a row to the table above.
3. Move it out of the backlog below if it was listed there.

## Backlog

Ideas discussed but not started, roughly in order of expected daily usefulness.

| Idea | Notes |
|---|---|
| Usage meter for two accounts | Rate-limit usage per Claude account. Depends on whether Claude Code exposes limit data to the statusline command; unverified. Fallback is token totals from transcripts. |
| Long-task progress | `tb run <command>` wrapper; bar shows elapsed time against the previous run of the same command, then green or red. |
| Environment switcher | Shows the active AWS profile / kube context / `.env`, turning red on production. |
| Listening ports | Dev servers currently listening; tap to open or kill. |
| Repo scripts | Tap to run `package.json` scripts of the current repo. Pairs with long-task progress. |
| Dev strip | Branch, Docker containers, CI state of the open PR. |
| PR indicator | Review requested, CI red, new comments, via `gh`. |
| Profile launcher | Open Claude Code in a given profile and recent project. |
| Virtual pet | Animated character driven by the same hook events as ClaudeStatus. For fun rather than use. |
