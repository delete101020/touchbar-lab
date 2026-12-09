import Foundation

/// The two reminders.
public enum BreakKind: String, Codable, Sendable, CaseIterable {
    case breakTime = "break"
    case water
}

/// What the user sees, highest precedence first.
public enum BreakPhase: String, Codable, Sendable {
    /// "Pause reminders 1 h" is on: nothing nudges.
    case paused
    /// Continuous work reached `workMinutes`: the break reminder is showing.
    case breakDue = "break-due"
    /// The break reminder was snoozed and is still due afterwards.
    case snoozed
    /// The last sample saw an idle gap of at least `shortIdle` (accumulation paused).
    case idle
    case working
}

/// Something `sample` noticed (for the log and for persistence).
public enum BreakEvent: Equatable, Sendable {
    /// An idle gap, sleep or lock of at least `breakMinutes` reset the work time.
    case breakDetected(seconds: TimeInterval)
    /// Local midnight passed: today's glass count went back to 0.
    case newDay
}

/// The break / water state machine.
///
/// Pure: it never reads the clock, a timer or the system. The app feeds it
/// `sample(now:idleSeconds:)` every ~15 s (idle = seconds since the last input event of
/// any kind) and asks `nudges(now:quiet:)` which reminders to show. All times are
/// explicit, and the calendar (for local midnight) is injected.
///
/// Rules:
/// - Work time accumulates while the user is active. An idle gap shorter than
///   `BreakTuning.shortIdle` still counts as working; a longer one pauses accumulation;
///   one of at least `breakMinutes` is a break and resets work time to 0.
/// - A wall-clock gap between two samples (sleep), or an away period reported with
///   `awayBegan` / `awayEnded` (screen lock, sleep), of at least `breakMinutes` is also a
///   break. Away time never counts as work, even if a stray input event arrives.
/// - Water time ("presence") accumulates exactly like work time but is not reset by a
///   break; only "Drank" (and local midnight) resets it.
/// - A due reminder nudges at most once per `renudgeMinutes`, never while paused, and is
///   deferred (not consumed) while `quiet` (permission request, meeting) or while the user
///   is idle, so it fires as soon as that ends.
public struct BreakTracker: Equatable, Sendable {
    public private(set) var settings: BreakSettings
    public var calendar: Calendar

    public private(set) var lastSampleAt: Date?
    public private(set) var lastIdleSeconds: TimeInterval = 0
    /// Continuous work since the last break.
    public private(set) var workedSeconds: TimeInterval = 0
    /// Active time since the last glass of water.
    public private(set) var presenceSeconds: TimeInterval = 0
    public private(set) var lastBreakAt: Date?
    public private(set) var breakNudgedAt: Date?
    public private(set) var waterNudgedAt: Date?
    public private(set) var snoozedUntil: Date?
    public private(set) var pausedUntil: Date?
    /// Set by `awayBegan` (lock / sleep), cleared by `awayEnded`.
    public private(set) var awaySince: Date?
    /// Glasses drunk on `day`.
    public private(set) var glasses: Int
    /// Local day of `glasses`, "yyyy-MM-dd".
    public private(set) var day: String
    /// Reminders due but held back by the last `nudges` call (quiet or idle).
    public private(set) var deferred: [BreakKind] = []
    /// The current long idle run was already counted as a break.
    private var breakCounted = false

    public init(settings: BreakSettings = BreakSettings(), calendar: Calendar = .current, now: Date,
                glasses: Int = 0, glassesDay: String? = nil) {
        self.settings = settings.clamped()
        self.calendar = calendar
        let today = Self.dayKey(now, calendar)
        self.day = today
        self.glasses = glassesDay == today ? min(max(0, glasses), BreakTuning.maxGlasses) : 0
    }

    public static func dayKey(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public mutating func apply(_ s: BreakSettings) { settings = s.clamped() }

    // MARK: Samples

    /// Feeds one idle-time sample. Returns what changed (breaks, a new day).
    @discardableResult
    public mutating func sample(now: Date, idleSeconds: TimeInterval) -> [BreakEvent] {
        var events: [BreakEvent] = []
        if rollOver(now) { events.append(.newDay) }
        let idle = idleSeconds.isFinite ? max(0, idleSeconds) : 0
        lastIdleSeconds = idle
        let breakLength = settings.breakSeconds

        guard let last = lastSampleAt, now > last else {
            // First sample, or the clock went backwards: start measuring from here.
            lastSampleAt = now
            if idle >= breakLength {
                events += registerBreak(seconds: idle, now: now, stillIdle: true)
            }
            return events
        }
        let dt = now.timeIntervalSince(last)
        lastSampleAt = now

        if let a = awaySince {
            // Locked / asleep: nothing counts as work (a bumped mouse is not work); long
            // enough, and it is a break (reported once).
            let away = max(0, now.timeIntervalSince(a))
            if away >= breakLength || idle >= breakLength {
                events += registerBreak(seconds: max(away, idle), now: now, stillIdle: true)
            }
            return events
        }
        if idle >= breakLength || dt >= breakLength {
            events += registerBreak(seconds: max(idle, dt), now: now, stillIdle: idle >= BreakTuning.shortIdle)
            return events
        }
        if idle < BreakTuning.shortIdle { breakCounted = false }

        // Short gaps count as work; during a long gap only the part before it began does.
        let active = idle < BreakTuning.shortIdle ? dt : max(0, dt - idle)
        workedSeconds += active
        presenceSeconds += active
        return events
    }

    /// The screen locked or the Mac is going to sleep. Until `awayEnded`, samples add no
    /// work time, and once the away time reaches `breakMinutes` it is a break.
    public mutating func awayBegan(at now: Date) {
        if awaySince == nil { awaySince = now }
    }

    /// Unlocked / woke up. A long enough away period is a break (if a sample has not
    /// already counted it); a shorter one only pauses accumulation.
    @discardableResult
    public mutating func awayEnded(at now: Date) -> [BreakEvent] {
        guard let a = awaySince else { return [] }
        awaySince = nil
        var events: [BreakEvent] = []
        if rollOver(now) { events.append(.newDay) }
        let away = max(0, now.timeIntervalSince(a))
        if away >= settings.breakSeconds { events += registerBreak(seconds: away, now: now, stillIdle: false) }
        breakCounted = false
        // The away period is not credited to the next sample's interval.
        if let last = lastSampleAt, last > now { return events }
        lastSampleAt = now
        lastIdleSeconds = 0
        return events
    }

    private mutating func registerBreak(seconds: TimeInterval, now: Date, stillIdle: Bool) -> [BreakEvent] {
        let fresh = !breakCounted
        workedSeconds = 0
        breakNudgedAt = nil
        snoozedUntil = nil
        if fresh { lastBreakAt = now }
        // While the same idle run continues, report it once.
        breakCounted = stillIdle
        return fresh ? [.breakDetected(seconds: seconds)] : []
    }

    /// Local midnight: today's count starts at 0, and so does the water interval.
    @discardableResult
    private mutating func rollOver(_ now: Date) -> Bool {
        let today = Self.dayKey(now, calendar)
        guard today != day else { return false }
        day = today
        glasses = 0
        presenceSeconds = 0
        waterNudgedAt = nil
        return true
    }

    /// Checks for local midnight without a sample (e.g. before showing the count).
    @discardableResult
    public mutating func refreshDay(now: Date) -> Bool { rollOver(now) }

    // MARK: Nudges

    public func isPaused(now: Date) -> Bool { pausedUntil.map { now < $0 } ?? false }
    public func isSnoozed(now: Date) -> Bool { snoozedUntil.map { now < $0 } ?? false }

    /// Work time reached the limit (ignoring snooze / pause).
    public var breakOverdue: Bool { settings.breakEnabled && workedSeconds >= settings.workSeconds }
    public var waterOverdue: Bool { settings.waterEnabled && presenceSeconds >= settings.waterSeconds }

    /// The break reminder is showing (strip sign, launcher colour) until a break, a snooze or a pause.
    public func breakDue(now: Date) -> Bool { breakOverdue && !isSnoozed(now: now) && !isPaused(now: now) }
    /// The water reminder is showing until "Drank" or a pause.
    public func waterDue(now: Date) -> Bool { waterOverdue && !isPaused(now: now) }

    /// Which reminders to flash now. Records the nudge time of each one returned, so the
    /// next of the same kind comes no sooner than `renudgeMinutes` later. While `quiet`
    /// (a permission request or a meeting) or while the user is idle, due reminders are
    /// held back in `deferred` and not recorded.
    public mutating func nudges(now: Date, quiet: Bool) -> [BreakKind] {
        rollOver(now)
        var ready: [BreakKind] = []
        if breakDue(now: now), spaced(breakNudgedAt, now) { ready.append(.breakTime) }
        if waterDue(now: now), spaced(waterNudgedAt, now) { ready.append(.water) }
        let away = awaySince != nil || lastIdleSeconds >= BreakTuning.shortIdle
        if quiet || away {
            deferred = ready
            return []
        }
        deferred = []
        for k in ready {
            switch k {
            case .breakTime: breakNudgedAt = now
            case .water: waterNudgedAt = now
            }
        }
        return ready
    }

    private func spaced(_ last: Date?, _ now: Date) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= settings.renudgeSeconds || now < last
    }

    // MARK: User actions

    /// "I took a break".
    public mutating func tookBreak(now: Date) {
        workedSeconds = 0
        breakNudgedAt = nil
        snoozedUntil = nil
        lastBreakAt = now
    }

    /// "Snooze 10 min". When it ends the reminder (if still due) nudges at once.
    public mutating func snooze(now: Date, seconds: TimeInterval = BreakTuning.snoozeSeconds) {
        snoozedUntil = now.addingTimeInterval(seconds)
        breakNudgedAt = nil
    }

    /// "Drank": resets the water interval and counts a glass. Returns today's count.
    @discardableResult
    public mutating func drank(now: Date) -> Int {
        rollOver(now)
        glasses = min(glasses + 1, BreakTuning.maxGlasses)
        presenceSeconds = 0
        waterNudgedAt = nil
        return glasses
    }

    /// "Pause reminders 1 h". Time is still tracked; nothing nudges until it ends.
    public mutating func pause(now: Date, seconds: TimeInterval = BreakTuning.pauseSeconds) {
        pausedUntil = now.addingTimeInterval(seconds)
    }

    public mutating func resume() { pausedUntil = nil }

    // MARK: Debug helpers (the app exposes them only under --debug)

    /// Makes a reminder due now and clears its spacing, snooze and the pause.
    public mutating func forceDue(_ kind: BreakKind) {
        pausedUntil = nil
        switch kind {
        case .breakTime:
            workedSeconds = max(workedSeconds, settings.workSeconds)
            breakNudgedAt = nil
            snoozedUntil = nil
        case .water:
            presenceSeconds = max(presenceSeconds, settings.waterSeconds)
            waterNudgedAt = nil
        }
    }

    public mutating func setGlasses(_ n: Int, now: Date) {
        rollOver(now)
        glasses = min(max(0, n), BreakTuning.maxGlasses)
    }

    // MARK: Derived

    public func phase(now: Date) -> BreakPhase {
        if isPaused(now: now) { return .paused }
        if breakDue(now: now) { return .breakDue }
        if breakOverdue && isSnoozed(now: now) { return .snoozed }
        if awaySince != nil || lastIdleSeconds >= BreakTuning.shortIdle { return .idle }
        return .working
    }

    /// 0 right after a break, 1 when the break is due.
    public var breakProgress: Double {
        guard settings.breakEnabled else { return 0 }
        return min(1, workedSeconds / settings.workSeconds)
    }

    public var waterProgress: Double {
        guard settings.waterEnabled else { return 0 }
        return min(1, presenceSeconds / settings.waterSeconds)
    }

    /// When the break reminder will next flash, assuming the user keeps working
    /// (nil = break reminder off).
    public func nextBreakNudge(now: Date) -> Date? {
        guard settings.breakEnabled else { return nil }
        var at: Date
        if breakOverdue {
            at = breakNudgedAt.map { $0.addingTimeInterval(settings.renudgeSeconds) } ?? now
            if let s = snoozedUntil, s > at { at = s }
        } else {
            at = now.addingTimeInterval(settings.workSeconds - workedSeconds)
        }
        return notBefore(at, now)
    }

    /// When the water reminder will next flash, assuming the user stays present.
    public func nextWaterNudge(now: Date) -> Date? {
        guard settings.waterEnabled else { return nil }
        let at = waterOverdue
            ? waterNudgedAt.map { $0.addingTimeInterval(settings.renudgeSeconds) } ?? now
            : now.addingTimeInterval(settings.waterSeconds - presenceSeconds)
        return notBefore(at, now)
    }

    private func notBefore(_ at: Date, _ now: Date) -> Date {
        var t = max(at, now)
        if let p = pausedUntil, p > t { t = p }
        return t
    }
}
