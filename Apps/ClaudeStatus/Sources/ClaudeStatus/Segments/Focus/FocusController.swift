import AVFoundation
import Carbon.HIToolbox
import ClaudeStatusCore
import CoreAudio
import FocusCore
import os

/// Output-only AVAudioEngine playing FocusMixer's noise. It NEVER touches
/// `engine.inputNode`, so no input device is opened and no microphone prompt can appear.
@MainActor
final class FocusAudio {
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let mixer: OSAllocatedUnfairLock<FocusMixer>
    let silent: Bool
    private(set) var isRunning = false
    private var configObserver: NSObjectProtocol?
    /// Set by FocusController: whether the engine should be running.
    var wantsRunning = false

    init(kind: NoiseKind, silent: Bool) {
        self.silent = silent
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        mixer = OSAllocatedUnfairLock(initialState: FocusMixer(kind: kind, sampleRate: rate > 0 ? rate : 48_000, muted: silent))
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.configurationChanged() }
        }
    }

    private func attachIfNeeded() {
        guard source == nil else { return }
        let rate = mixer.withLock { $0.sampleRate }
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let node = AVAudioSourceNode(format: format, renderBlock: Self.renderBlock(mixer))
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        // Debug silent mode: muted in the mixer AND zero output volume.
        engine.mainMixerNode.outputVolume = silent ? 0 : 1
        source = node
    }

    /// Built outside the main actor: the block runs on the real-time audio thread, and a
    /// closure formed inside a @MainActor method would inherit (and assert) main isolation.
    private nonisolated static func renderBlock(_ box: OSAllocatedUnfairLock<FocusMixer>) -> AVAudioSourceNodeRenderBlock {
        return { _, _, frames, abl -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            guard let first = buffers.first, let p = first.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let n = Int(frames)
            box.withLockUnchecked { $0.render(UnsafeMutableBufferPointer(start: p, count: n)) }
            for b in buffers.dropFirst() {
                b.mData?.copyMemory(from: p, byteCount: n * MemoryLayout<Float>.size)
            }
            return noErr
        }
    }

    func ensureRunning() {
        wantsRunning = true
        guard !isRunning else { return }
        attachIfNeeded()
        do {
            try engine.start()
            isRunning = true
            log("focus: audio engine started (output only\(silent ? ", SILENT debug mode" : ""))")
        } catch {
            log("focus: audio engine start FAILED: \(error)")
        }
    }

    func stopEngine() {
        wantsRunning = false
        guard isRunning else { return }
        engine.stop()
        isRunning = false
        log("focus: audio engine stopped")
    }

    private func configurationChanged() {
        // Output device changed: the engine stops itself; restart if we were playing.
        isRunning = engine.isRunning
        log("focus: audio configuration changed (running=\(isRunning), wanted=\(wantsRunning))")
        if wantsRunning && !isRunning {
            wantsRunning = false
            ensureRunning()
        }
    }

    func setTarget(_ g: Float, fade: Double) { mixer.withLock { $0.setTarget(g, fadeSeconds: fade) } }
    func setKind(_ k: NoiseKind) { mixer.withLock { $0.setKind(k) } }

    struct Levels { var gain: Float; var target: Float; var rms: Float; var peak: Float; var silentNow: Bool }
    var levels: Levels {
        mixer.withLock { Levels(gain: $0.gain, target: $0.target, rms: $0.lastRMS, peak: $0.lastOutputPeak, silentNow: $0.isSilent) }
    }
}

/// Watches Core Audio's "device is running somewhere" on the default input device.
/// It only READS device properties; it never opens the device.
@MainActor
final class MicMonitor {
    var onChange: (() -> Void)?
    private(set) var device = AudioObjectID(kAudioObjectUnknown)
    /// nil = unknown / unavailable (see `note`).
    private(set) var running: Bool?
    private(set) var note: String?
    private var runningListener: AudioObjectPropertyListenerBlock?
    private var systemListener: AudioObjectPropertyListenerBlock?

    private static func address(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func readUInt32(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> UInt32? {
        var addr = address(sel)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func defaultDevice(input: Bool) -> AudioObjectID {
        readUInt32(AudioObjectID(kAudioObjectSystemObject),
                   input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
            ?? AudioObjectID(kAudioObjectUnknown)
    }

    func start() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.attach(reason: "default device changed") }
        }
        systemListener = block
        for sel in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var addr = Self.address(sel)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main, block)
        }
        attach(reason: "start")
    }

    private func attach(reason: String) {
        let newDevice = Self.defaultDevice(input: true)
        if newDevice != device {
            if let l = runningListener, device != kAudioObjectUnknown {
                var addr = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
                AudioObjectRemovePropertyListenerBlock(device, &addr, .main, l)
            }
            runningListener = nil
            device = newDevice
            if device != kAudioObjectUnknown {
                let l: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
                var addr = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
                if AudioObjectAddPropertyListenerBlock(device, &addr, .main, l) == noErr { runningListener = l }
            }
            log("focus: mic monitor watching input device \(device) (\(reason))")
        }
        refresh()
    }

    private func refresh() {
        let old = running
        if device == kAudioObjectUnknown {
            running = nil
            note = "no default input device"
        } else if device == Self.defaultDevice(input: false) {
            // A headset whose mic and speaker are one Core Audio device: our own output
            // would look like "in use", so the signal is unusable.
            running = nil
            note = "input and output share one device (headset); meeting detection off"
        } else {
            running = Self.readUInt32(device, kAudioDevicePropertyDeviceIsRunningSomewhere).map { $0 != 0 }
            note = running == nil ? "property unreadable" : nil
        }
        if old != running {
            log("focus: mic in use by another process = \(running.map(String.init) ?? "unknown")\(note.map { " (\($0))" } ?? "")")
        }
        onChange?()
    }
}

/// The focus-sounds segment: intent, timer, meeting/Claude reactions → gain.
@MainActor
final class FocusController {
    let silent: Bool
    /// From the config file (`segments.focus`); defaults until `apply` is called.
    private(set) var settings = FocusSettings()
    private var micStarted = false
    private let store: FocusPrefsStore
    private(set) var prefs: FocusPrefs
    /// Only explicit user actions set this to true. Never persisted (no autoplay).
    private(set) var userPlaying = false
    private(set) var timer = FocusTimer()
    private var meeting = MeetingDetector()
    private var dip = DipCue()
    private(set) var permissionPending = false
    /// Debug: simulated microphone state (nil = Core Audio).
    private var micOverride: Bool?
    let mic = MicMonitor()
    private let audio: FocusAudio
    private(set) var state: FocusState = .stopped
    private var stopFade = FocusTuning.fadeOutSeconds
    private var tickTimer: Timer?
    private(set) var lastEvent: String?

    /// State changed (rebuild UI).
    var onStateChange: (() -> Void)?
    /// Periodic (~4 Hz while active): update remaining time in place.
    var onTick: (() -> Void)?

    init(silent: Bool) {
        self.silent = silent
        let file = silent ? "focus-prefs-debug.json" : "focus-prefs.json"
        store = FocusPrefsStore(path: (Paths.supportDir as NSString).appendingPathComponent(file))
        prefs = store.load()
        audio = FocusAudio(kind: prefs.sound, silent: silent)
        log("focus: ready (stopped; sound=\(prefs.sound.rawValue) volume=\(String(format: "%.2f", prefs.volume))\(silent ? "; SILENT debug mode" : ""))")
    }

    /// Config changed: applies at once (a running duck / cue picks up the new ratio).
    func apply(_ s: FocusSettings) {
        guard s != settings else { return }
        settings = s
        meeting.resumeDelay = s.meetingResumeDelay
        log("focus: settings duck=\(s.duckRatio) dip=\(s.dipRatio) meetingResume=\(s.meetingResumeDelay)s timers=\(s.timerPresets)")
        update()
        onStateChange?()
    }

    func start() {
        // Safe to call again after shutdown() (the segment re-enabled by config):
        // the Core Audio listeners are added once.
        guard !micStarted else { return }
        micStarted = true
        mic.onChange = { [weak self] in self?.micChanged() }
        mic.start()
    }

    /// Quit, or the segment was disabled: silence and forget the session (never resumes on its own).
    func shutdown() {
        if userPlaying { event("stop via shutdown") }
        userPlaying = false
        timer.cancel()
        dip.cancel()
        state = .stopped
        tickTimer?.invalidate()
        tickTimer = nil
        audio.stopEngine()
    }

    var inMeeting: Bool { meeting.inMeeting(now: Date()) }
    var remaining: TimeInterval? { timer.remaining(now: Date()) }
    var progress: Double? { timer.progress(now: Date()) }

    // MARK: User actions (the only way sound starts)

    func play(via source: String) {
        guard !userPlaying else { return }
        userPlaying = true
        event("play via \(source)")
        update()
    }

    func stop(via source: String) {
        guard userPlaying else { return }
        userPlaying = false
        timer.cancel()
        dip.cancel()
        stopFade = FocusTuning.fadeOutSeconds
        event("stop via \(source)")
        update()
    }

    func toggle(via source: String) { userPlaying ? stop(via: source) : play(via: source) }

    func setSound(_ k: NoiseKind, via source: String) {
        guard k != prefs.sound else { return }
        prefs.sound = k
        audio.setKind(k)
        savePrefs()
        event("sound \(k.rawValue) via \(source)")
        onStateChange?()
    }

    func setVolume(_ v: Double, final: Bool, via source: String) {
        prefs.volume = max(0, min(1, v))
        update()
        if final {
            savePrefs()
            event(String(format: "volume %.2f via %@", prefs.volume, source))
        }
    }

    /// nil = no timer. Starting a timer starts playback.
    func setTimer(minutes: Double?, via source: String) {
        if let m = minutes {
            timer.start(minutes: m, now: Date())
            event("timer \(m) min via \(source)")
            if !userPlaying { play(via: "timer") }
        } else {
            timer.cancel()
            event("timer off via \(source)")
        }
        update()
        onStateChange?()
    }

    // MARK: Reactions (only lower / suspend what the user started)

    func setPermissionPending(_ pending: Bool) {
        guard pending != permissionPending else { return }
        permissionPending = pending
        update()
    }

    /// A Claude Code session finished its turn: brief dip-and-return cue.
    func turnFinished() {
        guard state == .playing else { return }
        let now = Date()
        if dip.trigger(now: now) {
            event("turn-finished cue")
            update()
            DispatchQueue.main.asyncAfter(deadline: .now() + DipCue.duration + 0.02) { [weak self] in
                MainActor.assumeIsolated { self?.update() }
            }
        }
    }

    /// Debug: simulate the microphone (true/false) or go back to Core Audio (nil).
    func setMicOverride(_ v: Bool?) {
        micOverride = v
        event("mic \(v.map { $0 ? "simulated ON" : "simulated OFF" } ?? "real (Core Audio)")")
        micChanged()
    }

    private func micChanged() {
        let now = Date()
        meeting.update(micRunning: micOverride ?? (mic.running ?? false), now: now)
        update()
        if let r = meeting.resumeAt(now: now) {
            DispatchQueue.main.asyncAfter(deadline: .now() + r.timeIntervalSince(now) + 0.05) { [weak self] in
                MainActor.assumeIsolated { self?.update() }
            }
        }
    }

    // MARK: Engine

    private func update() {
        let now = Date()
        if userPlaying, timer.isRunning, timer.isExpired(now: now) {
            timer.cancel()
            userPlaying = false
            dip.cancel()
            stopFade = FocusTuning.timerEndFadeSeconds
            event("timer ended: fading out over \(FocusTuning.timerEndFadeSeconds) s")
        }
        let out = FocusPolicy.decide(FocusInputs(userPlaying: userPlaying, volume: prefs.volume,
                                                 inMeeting: meeting.inMeeting(now: now),
                                                 permissionPending: permissionPending,
                                                 dipping: dip.isDipping(now: now), stopFadeSeconds: stopFade,
                                                 duckRatio: settings.duckRatio, dipRatio: settings.dipRatio),
                                     previous: state)
        audio.setTarget(out.targetGain, fade: out.fadeSeconds)
        if out.targetGain > 0 { audio.ensureRunning() }
        if out.state != state {
            log("focus: \(state.rawValue) -> \(out.state.rawValue) (target gain \(String(format: "%.3f", out.targetGain)), fade \(out.fadeSeconds) s)")
            state = out.state
            onStateChange?()
        }
        let active = userPlaying || audio.isRunning
        if active && tickTimer == nil {
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            RunLoop.main.add(t, forMode: .common)
            tickTimer = t
        } else if !active, let t = tickTimer {
            t.invalidate()
            tickTimer = nil
        }
    }

    private func tick() {
        update()
        // Stop the engine once faded to silence (paused, or stopped).
        if audio.isRunning, audio.levels.silentNow { audio.stopEngine(); update() }
        onTick?()
    }

    private func savePrefs() {
        do { try store.save(prefs) } catch { log("focus: saving prefs FAILED: \(error)") }
    }

    private func event(_ s: String) {
        lastEvent = s
        log("focus: \(s)")
    }

    func snapshot(modeShown: Bool) -> FocusSnapshot {
        let l = audio.levels
        let now = Date()
        return FocusSnapshot(state: state, userPlaying: userPlaying, sound: prefs.sound, volume: prefs.volume,
                             timerMinutes: timer.minutes, remainingSeconds: timer.remaining(now: now),
                             inMeeting: meeting.inMeeting(now: now),
                             micSource: micOverride == nil ? "core-audio" : "simulated",
                             micRunningReal: mic.running, micNote: mic.note,
                             permissionPending: permissionPending, targetGain: l.target, currentGain: l.gain,
                             generatedRMS: l.rms, outputPeak: l.peak, engineRunning: audio.isRunning,
                             silent: silent, focusModeShown: modeShown, lastEvent: lastEvent)
    }
}
