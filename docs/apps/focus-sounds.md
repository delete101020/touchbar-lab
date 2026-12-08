# Focus Sounds

Generated background noise (white, pink, brown) on the Touch Bar, with its own
volume and a focus timer. It steps aside for Claude Code and for meetings.

- **Status**: first version written on `feat/focus-sounds` (2026-12-08). Not yet
  heard: every run so far was in silent debug mode.
- **Code**: a segment inside the ClaudeStatus app
  (`Apps/ClaudeStatus/Sources/ClaudeStatus/Segments/Focus/`: `FocusSegment.swift` for the
  bar, `FocusController.swift` for audio and policy), with its pure logic in the
  `FocusCore` library target. Debug commands: `fake-event focus …`
  (= `fake-event segment focus …`). `TouchSlider` and `DrainBar`
  are in TouchBarKit.
- **Hotkey**: ⌃⌥⌘N toggles playback.

## Verified

Every live run used `--debug --debug-silent`: the audio engine runs and the
generator computes samples, but the output buffer is zeros and the engine's
output volume is 0. Nothing was played on the speakers.

- Clean build; 82 unit tests pass (21 of them in FocusCore).
- Generators, offline: output stays within [-1, 1]. RMS is about 0.2 for all three
  kinds (white 0.20, pink 0.20, brown 0.18). There is no DC offset or drift over
  one minute. Spectral tilt from 200 Hz to 6400 Hz (5 octaves) is: white 1.07×
  (flat), pink 35× (theory 32×), brown 650× (theory 1024×, flattened by the leak
  below about 150 Hz).
- Mixer, offline: fades have no jumps, and a fade takes its stated duration from
  any level. A sound switch fades through silence. Muted mode writes zeros but
  still generates samples.
- Live, from the status snapshot and the log:
  - Nothing plays at launch.
  - Play ramps up to the gain for the volume (volume²), with output peak 0.
  - A sound switch and a volume change work, and they are saved to
    `focus-prefs-debug.json` at mode 0600.
  - A pending permission request ducks the level to 25%, and answering restores it.
  - A Stop event gives a dip to 30% and back, rate-limited to once per 3 s.
  - Simulated mic-on pauses playback and stops the engine. Mic-off resumes 4.1 s later.
  - Meeting beats permission.
  - Stopped beats everything: a meeting and a permission request never start sound.
  - Timer expiry fades out over exactly 5.0 s, then stops the engine.
  - A timer that expires during a meeting leaves playback stopped after the meeting.
- Focus debug commands (now `debug-segment` messages for segment `focus`) are ignored without `--debug`. Under `--debug` without
  `--debug-silent`, both `play` and a timer that would start playback are refused.
- Mic detection reads the real Core Audio property. With the MacBook Pro
  microphone as default input it returned "not running".
  The TCC log for the whole session shows **no microphone request** from
  ClaudeStatus: zero `kTCCServiceMicrophone` entries. The only other entries were
  the existing Accessibility check from the clipboard segment, and a
  ScreenCapture check made by coreaudiod when the app connects.
- Both global hotkeys register (⌃⌥⌘V and ⌃⌥⌘N).
- On the physical bar (`screencapture -b`):
  - Focus mode.
  - The playing sign on the sessions bar and in the Control Strip.
  - A permission request taking over focus mode, then focus mode coming back
    after the answer.

## Not yet verified

- **How it sounds**, on speakers and on headphones. That includes the loudness
  match between kinds, the absence of clicks on start, stop and switch, and how
  the duck and dip feel.
- The volume slider and the segmented controls under a finger.
- Pressing ⌃⌥⌘N.
- A real meeting with a real microphone: true detection of "in use by another
  process", and switching the default input device during a meeting.
- Playback across an output device change (for example plugging in headphones).
  The engine restarts on the configuration-change notification. This is untested.

## Known limits

- **Headsets turn meeting detection off.** When the default input and output are
  the same device (most USB or Bluetooth headsets), Core Audio reports "running"
  for our own output too. Detection is then disabled, and the status shows the
  reason. Built-in mic plus any output works.
- "Running somewhere" means *any* process has the input open. That includes
  dictation, voice memos and Siri, not only meeting apps.
- Brown noise is a leaky integrator. Below about 150 Hz it is flatter than true
  brown noise, which keeps it free of drift.
- The Control Strip slot is fixed at about 55 pt by the system. While the sign is
  shown there, it replaces the session count with "♪" and the minutes left.
- The timer is wall-clock. It is not saved across a restart, and neither is
  "playing" (by design).

## What it is for

Background noise to mask an open office, started from the bar and stopped
without hunting for a browser tab. It should never get in the way. Claude asking
for permission, Claude finishing a turn, and a call starting are all moments to
hear something else.

## Design decisions

| Decision | Why |
|---|---|
| Generated in-process, no audio files | Three noises are a few lines of DSP each. Nothing to ship, license or loop. |
| Own volume, never the system volume | Changing system output would surprise the user and affect every other app. |
| Volume curve gain = volume² | Closer to perceived loudness than a linear curve. |
| Never autoplay | Nothing plays at launch, after a restart or on any event. Only the user starts sound, and events only lower or pause it. "Playing" is never saved. |
| Precedence: stopped > meeting > ducked > dip > playing | One pure function (`FocusPolicy.decide`) decides the target level, so the rules are unit-tested together. |
| Duck to 25% while a permission request is pending | Quiet enough to notice the bar, loud enough not to jar when it returns. |
| Dip to 30% for about 1.6 s on a Stop event | A cue that a turn finished, without adding a sound. Rate-limited to once per 3 s, and only while actually playing. |
| Meeting = default input device "running somewhere" | `kAudioDevicePropertyDeviceIsRunningSomewhere` is a read-only device property. Reading it opens no input and triggers no microphone prompt. The app never touches `AVAudioEngine.inputNode`. |
| Resume 4 s after the mic stops | Rides over brief mic gaps (mute toggles, app switching). |
| **The timer keeps counting during a meeting** | It is a time box, like a Pomodoro. A meeting that eats the slot should not stretch it. If it expires during the meeting, playback ends and does not resume. |
| Timer end fades over 5 s, other fades 0.25 to 1.5 s | A slow end is a gentle signal. User actions should feel immediate. |
| The engine stops once faded to silence | No idle audio thread while stopped or paused. |
| Starting a timer starts playback | Choosing a time box means "focus now". |
| A permission request pre-empts the whole bar | Same rule as the other segments. Allow / Deny are unchanged. |
| Silent debug mode | Live tests check levels via the status snapshot without making sound. |

## Deferred

- Natural recordings (rain, café, waves).
- A per-app list of what counts as a meeting.
- Saving the timer across restarts.
