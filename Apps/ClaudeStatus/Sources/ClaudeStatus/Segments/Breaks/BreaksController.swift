import AppKit
import BreakCore
import ClaudeStatusCore
import CoreGraphics

/// The break / water reminders' app side: samples the idle time, watches lock / sleep,
/// the microphone and Claude permission requests, persists today's glass count, and
/// asks the pure `BreakTracker` what to do. No bar code here (see BreaksSegment).
///
/// Activity = `CGEventSource.secondsSinceLastEventType(.combinedSessionState, anyInput)`:
/// the time since the last input event of any kind. It needs no permission and reveals
/// nothing about what was typed or clicked. No event taps, no input monitoring.
@MainActor
final class BreaksController {
    let debug: Bool
    private(set) var settings = BreakSettings()
    private(set) var tracker: BreakTracker
    private let store: WaterLogStore
    private var saved: WaterLogStore.Entry?

    /// Debug: a simulated clock (`advance`, `sample`). While simulated, the real sampler
    /// is ignored so the state stays where the commands put it.
    private(set) var simulated = false
    private var clockOffset: TimeInterval = 0
    var now: Date { Date().addingTimeInterval(clockOffset) }

    private var sampler: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var running = false

    /// Meeting = the default input device is in use by some process. Reuses the focus
    /// segment's read-only Core Audio monitor (a second instance; it opens no device).
    private var mic: MicMonitor?
    private var micOverride: Bool?
    private(set) var permissionPending = false
    private(set) var lastEvent: String?
    private(set) var lastNudge: String?
    private var lastDeferred: [BreakKind] = []

    /// Something the bar shows changed (rebuild).
    var onChange: (() -> Void)?
    /// A sample arrived and nothing structural changed (update labels in place).
    var onTick: (() -> Void)?
    /// Reminders to flash now (already cleared of permission / meeting / idle).
    var onNudge: (([BreakKind]) -> Void)?

    init(debug: Bool) {
        self.debug = debug
        let file = debug ? "breaks-water-debug.json" : "breaks-water.json"
        store = WaterLogStore(path: (Paths.supportDir as NSString).appendingPathComponent(file))
        let entry = store.load()
        saved = entry
        tracker = BreakTracker(settings: BreakSettings(), calendar: .autoupdatingCurrent, now: Date(),
                               glasses: entry?.glasses ?? 0, glassesDay: entry?.day)
        log("breaks: ready (water today \(tracker.glasses))")
    }

    var inMeeting: Bool { micOverride ?? (mic?.running ?? false) }
    var quiet: Bool { permissionPending || inMeeting }

    // MARK: Lifecycle

    func apply(_ s: BreakSettings) {
        guard s != settings else { return }
        settings = s
        log("breaks: settings break=\(s.breakEnabled) work=\(s.workMinutes)m break=\(s.breakMinutes)m renudge=\(s.renudgeMinutes)m water=\(s.waterEnabled) every \(s.waterIntervalMinutes)m goal=\(s.dailyGoal)")
        change { $0.apply(s) }
        if running { evaluate() }
    }

    /// Repeatable (the config may disable and re-enable the segment).
    func start() {
        guard !running else { return }
        running = true
        if mic == nil {
            let m = MicMonitor()
            m.onChange = { [weak self] in self?.micChanged() }
            m.start()
            mic = m
        }
        let t = Timer(timeInterval: BreakTuning.sampleInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.timerFired() }
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        sampler = t
        observe()
        sampleNow()
        log("breaks: started (sampling idle time every \(Int(BreakTuning.sampleInterval)) s)")
    }

    func stop() {
        guard running else { return }
        running = false
        sampler?.invalidate()
        sampler = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        log("breaks: stopped")
    }

    private func observe() {
        let ws = NSWorkspace.shared.notificationCenter
        let dist = DistributedNotificationCenter.default()
        func add(_ center: NotificationCenter, _ name: Notification.Name, _ away: Bool) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { away ? self?.awayBegan(name.rawValue) : self?.awayEnded(name.rawValue) }
            }
            observers.append((center, token))
        }
        add(ws, NSWorkspace.willSleepNotification, true)
        add(ws, NSWorkspace.didWakeNotification, false)
        add(ws, NSWorkspace.sessionDidResignActiveNotification, true)
        add(ws, NSWorkspace.sessionDidBecomeActiveNotification, false)
        add(dist, Notification.Name("com.apple.screenIsLocked"), true)
        add(dist, Notification.Name("com.apple.screenIsUnlocked"), false)
    }

    // MARK: Sampling

    static func systemIdleSeconds() -> TimeInterval {
        // kCGAnyInputEventType (~0): keyboard, mouse, trackpad, tablet. Time only.
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    private func timerFired() {
        guard !simulated else {
            onTick?()   // keep countdowns in step; the state itself is frozen
            return
        }
        sampleNow()
    }

    private func sampleNow() {
        let idle = Self.systemIdleSeconds()
        feed(idle: idle, at: now)
        evaluate()
    }

    private func feed(idle: TimeInterval, at t: Date) {
        let events = change { $0.sample(now: t, idleSeconds: idle) }
        report(events)
    }

    private func report(_ events: [BreakEvent]) {
        for e in events {
            switch e {
            case .breakDetected(let s): event("break detected (\(Int(s / 60)) min away)")
            case .newDay: event("new day: water count reset")
            }
        }
    }

    private func awayBegan(_ why: String) {
        change { $0.awayBegan(at: now) }
        log("breaks: away (\(why))")
    }

    private func awayEnded(_ why: String) {
        let t = now
        let events = change { $0.awayEnded(at: t) }
        log("breaks: back (\(why))")
        report(events)
        if !simulated { sampleNow() }
    }

    /// Asks the tracker which reminders are due and hands them to the bar.
    func evaluate() {
        let q = quiet
        let due = change { $0.nudges(now: now, quiet: q) }
        if tracker.deferred != lastDeferred {
            lastDeferred = tracker.deferred
            if !lastDeferred.isEmpty {
                let why = permissionPending ? "permission request pending" : inMeeting ? "microphone in use" : "user idle / away"
                event("nudge \(lastDeferred.map(\.rawValue).joined(separator: "+")) deferred (\(why))")
            }
        }
        guard !due.isEmpty else { return }
        let names = due.map(\.rawValue).joined(separator: "+")
        lastNudge = "\(names) at \(Self.iso(now))"
        event("nudge \(names)")
        onNudge?(due)
    }

    // MARK: Claude, microphone

    func setPermissionPending(_ pending: Bool) {
        guard pending != permissionPending else { return }
        permissionPending = pending
        guard !pending else { return }
        // Answered: let the bar settle, then deliver what was held back.
        DispatchQueue.main.asyncAfter(deadline: .now() + BreakTuning.afterPermissionDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.running, !self.permissionPending else { return }
                self.evaluate()
            }
        }
    }

    private func micChanged() {
        guard running, !inMeeting else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.evaluate() }
        }
    }

    // MARK: User actions

    func tookBreak(via source: String) {
        change { $0.tookBreak(now: now) }
        event("took a break via \(source)")
    }

    func snooze(via source: String) {
        change { $0.snooze(now: now) }
        event("snoozed 10 min via \(source)")
    }

    func drank(via source: String) {
        let n = change { $0.drank(now: now) }
        event("drank via \(source) (\(n) today)")
    }

    func togglePause(via source: String) {
        if tracker.isPaused(now: now) {
            change { $0.resume() }
            event("reminders resumed via \(source)")
            evaluate()
        } else {
            change { $0.pause(now: now) }
            event("reminders paused 1 h via \(source)")
        }
    }

    // MARK: Debug (routed by the segment; --debug only)

    /// Switches to the simulated clock (the real sampler stops feeding the tracker).
    private func simulate() {
        if !simulated { log("breaks: simulated clock ON (real idle sampling ignored)") }
        simulated = true
    }

    /// One fake sample after advancing the clock by `advance` seconds.
    func debugSample(idle: TimeInterval, advance: TimeInterval) {
        simulate()
        clockOffset += max(0, advance)
        feed(idle: idle, at: now)
        evaluate()
    }

    /// Advances the simulated clock in 15 s samples, active (idle 0) or away (idle grows).
    func debugAdvance(seconds: TimeInterval, away: Bool) {
        simulate()
        var left = seconds
        var idle: TimeInterval = away ? tracker.lastIdleSeconds : 0
        while left > 0 {
            let step = min(BreakTuning.sampleInterval, left)
            left -= step
            clockOffset += step
            if away { idle += step }
            feed(idle: idle, at: now)
        }
        evaluate()
    }

    func debugForce(_ kind: BreakKind) {
        change { $0.forceDue(kind) }
        event("forced \(kind.rawValue) due (debug)")
        evaluate()
    }

    func debugGlasses(_ n: Int) { change { $0.setGlasses(n, now: now) } }

    func debugAway(_ begin: Bool) { begin ? awayBegan("debug") : awayEnded("debug") }

    func debugMic(_ v: Bool?) {
        micOverride = v
        event("mic \(v.map { $0 ? "simulated ON" : "simulated OFF" } ?? "real (Core Audio)")")
        micChanged()
        onChange?()
    }

    /// Back to the real clock and sampler (state kept).
    func debugReal() {
        simulated = false
        clockOffset = 0
        log("breaks: simulated clock OFF")
        sampleNow()
    }

    /// Fresh state (work, water, nudges, pause, today's count).
    func debugReset() {
        let t = now
        change {
            var fresh = BreakTracker(settings: settings, calendar: .autoupdatingCurrent, now: t)
            fresh.sample(now: t, idleSeconds: 0)
            $0 = fresh
        }
        event("reset (debug)")
    }

    // MARK: Helpers

    /// What the bar draws differently (a change means rebuild, otherwise update in place).
    private struct Visual: Equatable {
        var phase: BreakPhase
        var breakDue: Bool
        var waterDue: Bool
        var glasses: Int
        var day: String
        var settings: BreakSettings
    }

    private var visual: Visual {
        let t = now
        return Visual(phase: tracker.phase(now: t), breakDue: tracker.breakDue(now: t), waterDue: tracker.waterDue(now: t),
                      glasses: tracker.glasses, day: tracker.day, settings: tracker.settings)
    }

    /// Mutates the tracker, persists the count if it changed, and notifies the bar.
    @discardableResult
    private func change<R>(_ body: (inout BreakTracker) -> R) -> R {
        let before = visual
        let r = body(&tracker)
        persistIfNeeded()
        if visual != before { onChange?() } else { onTick?() }
        return r
    }

    private func persistIfNeeded() {
        let e = WaterLogStore.Entry(day: tracker.day, glasses: tracker.glasses)
        guard e != saved else { return }
        do {
            try store.save(e)
            saved = e
        } catch {
            log("breaks: saving water count FAILED: \(error)")
        }
    }

    private func event(_ s: String) {
        lastEvent = s
        log("breaks: \(s)")
    }

    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    // MARK: Snapshot (no user content: times and counts only)

    struct Snapshot: Encodable {
        let state: BreakPhase
        let workedSeconds: Double
        let presenceSeconds: Double
        let breakDue: Bool
        let waterDue: Bool
        let deferred: [BreakKind]
        let nextBreakNudgeAt: String?
        let nextBreakNudgeInSeconds: Double?
        let nextWaterNudgeAt: String?
        let nextWaterNudgeInSeconds: Double?
        let lastBreakAt: String?
        let snoozedUntil: String?
        let pausedUntil: String?
        let glasses: Int
        let dailyGoal: Int
        let day: String
        let lastIdleSeconds: Double
        let away: Bool
        let permissionPending: Bool
        let inMeeting: Bool
        let micSource: String
        let micRunningReal: Bool?
        let micNote: String?
        let clock: String
        let now: String
        let settings: BreakSettings
        let lastEvent: String?
        let lastNudge: String?
        let modeShown: Bool
    }

    func snapshot(modeShown: Bool) -> Snapshot {
        let t = now
        let nb = tracker.nextBreakNudge(now: t)
        let nw = tracker.nextWaterNudge(now: t)
        let active = { (d: Date?) in d.flatMap { $0 > t ? Self.iso($0) : nil } }
        return Snapshot(state: tracker.phase(now: t), workedSeconds: tracker.workedSeconds,
                        presenceSeconds: tracker.presenceSeconds,
                        breakDue: tracker.breakDue(now: t), waterDue: tracker.waterDue(now: t),
                        deferred: tracker.deferred,
                        nextBreakNudgeAt: nb.map(Self.iso), nextBreakNudgeInSeconds: nb.map { $0.timeIntervalSince(t) },
                        nextWaterNudgeAt: nw.map(Self.iso), nextWaterNudgeInSeconds: nw.map { $0.timeIntervalSince(t) },
                        lastBreakAt: tracker.lastBreakAt.map(Self.iso),
                        snoozedUntil: active(tracker.snoozedUntil), pausedUntil: active(tracker.pausedUntil),
                        glasses: tracker.glasses, dailyGoal: tracker.settings.dailyGoal, day: tracker.day,
                        lastIdleSeconds: tracker.lastIdleSeconds, away: tracker.awaySince != nil,
                        permissionPending: permissionPending, inMeeting: inMeeting,
                        micSource: micOverride == nil ? "core-audio" : "simulated",
                        micRunningReal: mic?.running, micNote: mic?.note,
                        clock: simulated ? "simulated" : "real", now: Self.iso(t),
                        settings: tracker.settings, lastEvent: lastEvent, lastNudge: lastNudge, modeShown: modeShown)
    }
}
