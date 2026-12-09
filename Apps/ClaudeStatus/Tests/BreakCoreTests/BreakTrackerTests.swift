import BarConfig
import Foundation
import Testing
@testable import BreakCore

/// A fixed calendar (UTC) so local midnight is deterministic.
private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

/// 2026-12-09 09:00:00 UTC.
private let t0 = Date(timeIntervalSince1970: 1_796_806_800)

private let minute: TimeInterval = 60

/// Drives a tracker with samples every `step` seconds.
private struct Driver {
    var tracker: BreakTracker
    var now: Date

    init(_ settings: BreakSettings = BreakSettings(), start: Date = t0, glasses: Int = 0, glassesDay: String? = nil) {
        tracker = BreakTracker(settings: settings, calendar: utc, now: start, glasses: glasses, glassesDay: glassesDay)
        now = start
        tracker.sample(now: now, idleSeconds: 0)
    }

    /// Active for `seconds` (idle stays 0), sampling every 15 s.
    @discardableResult
    mutating func work(_ seconds: TimeInterval, step: TimeInterval = 15) -> [BreakEvent] {
        var events: [BreakEvent] = []
        var left = seconds
        while left > 0 {
            let d = min(step, left)
            now += d
            left -= d
            events += tracker.sample(now: now, idleSeconds: 0)
        }
        return events
    }

    /// No input for `seconds`, sampling every 15 s (idle grows).
    @discardableResult
    mutating func idle(_ seconds: TimeInterval, step: TimeInterval = 15) -> [BreakEvent] {
        var events: [BreakEvent] = []
        var idle: TimeInterval = 0
        while idle < seconds {
            let d = min(step, seconds - idle)
            now += d
            idle += d
            events += tracker.sample(now: now, idleSeconds: idle)
        }
        return events
    }

    mutating func nudges(quiet: Bool = false) -> [BreakKind] { tracker.nudges(now: now, quiet: quiet) }
}

@Suite struct AccumulationTests {
    @Test func activeTimeAccumulates() {
        var d = Driver()
        d.work(10 * minute)
        #expect(d.tracker.workedSeconds == 10 * minute)
        #expect(d.tracker.presenceSeconds == 10 * minute)
        #expect(d.tracker.phase(now: d.now) == .working)
    }

    @Test func shortIdleGapsCountAsWorking() {
        var d = Driver()
        d.work(5 * minute)
        d.idle(45)                       // reading: under a minute
        d.work(5 * minute)
        #expect(d.tracker.workedSeconds == 10 * minute + 45)
    }

    @Test func longerIdleGapsPauseAccumulation() {
        var d = Driver()
        d.work(5 * minute)
        d.idle(3 * minute)               // over a minute, under the 5-minute break
        // Samples while idle < 60 s counted (45 s); after that nothing more.
        #expect(d.tracker.workedSeconds == 5 * minute + 45)
        #expect(d.tracker.phase(now: d.now) == .idle)
        d.work(minute)
        #expect(d.tracker.workedSeconds == 6 * minute + 45)
        #expect(d.tracker.phase(now: d.now) == .working)
    }

    @Test func aLongGapCreditsOnlyTheActivePartOfTheInterval() {
        var t = BreakTracker(calendar: utc, now: t0)
        t.sample(now: t0, idleSeconds: 0)
        // 4 minutes later (one late sample), idle for 3 of them: 1 minute was active.
        t.sample(now: t0 + 4 * minute, idleSeconds: 3 * minute)
        #expect(t.workedSeconds == minute)
    }

    @Test func badIdleValuesAreTreatedAsActive() {
        var t = BreakTracker(calendar: utc, now: t0)
        t.sample(now: t0, idleSeconds: 0)
        t.sample(now: t0 + 15, idleSeconds: -5)
        t.sample(now: t0 + 30, idleSeconds: .nan)
        #expect(t.workedSeconds == 30)
    }

    @Test func clockGoingBackwardsAddsNothing() {
        var d = Driver()
        d.work(minute)
        d.tracker.sample(now: d.now - 3600, idleSeconds: 0)
        #expect(d.tracker.workedSeconds == minute)
        #expect(d.tracker.lastSampleAt == d.now - 3600)
    }
}

@Suite struct BreakDetectionTests {
    @Test func idleAtLeastBreakLengthResetsWork() {
        var d = Driver()
        d.work(30 * minute)
        let events = d.idle(5 * minute)
        #expect(d.tracker.workedSeconds == 0)
        #expect(events == [.breakDetected(seconds: 5 * minute)])
        #expect(d.tracker.lastBreakAt == d.now)
    }

    @Test func aBreakIsReportedOncePerIdleRun() {
        var d = Driver()
        d.work(10 * minute)
        let events = d.idle(12 * minute)
        #expect(events.count == 1)
        d.work(minute)
        #expect(d.tracker.workedSeconds == minute)
        #expect(d.idle(6 * minute).count == 1)   // a second, separate break
    }

    @Test func idleJustUnderBreakLengthIsNotABreak() {
        var d = Driver()
        d.work(20 * minute)
        let events = d.idle(5 * minute - 15)
        #expect(events.isEmpty)
        #expect(d.tracker.workedSeconds == 20 * minute + 45)
    }

    @Test func breakLengthFollowsTheSetting() {
        var d = Driver(BreakSettings(breakMinutes: 2))
        d.work(20 * minute)
        d.idle(2 * minute)
        #expect(d.tracker.workedSeconds == 0)
    }

    @Test func breakDoesNotResetWater() {
        var d = Driver()
        d.work(20 * minute)
        d.idle(10 * minute)
        #expect(d.tracker.presenceSeconds == 20 * minute + 45)
    }

    @Test func sleepGapCountsAsABreak() {
        var d = Driver()
        d.work(40 * minute)
        // Lid closed: no samples for 20 minutes; on wake the user is active again.
        d.now += 20 * minute
        let events = d.tracker.sample(now: d.now, idleSeconds: 2)
        #expect(events == [.breakDetected(seconds: 20 * minute)])
        #expect(d.tracker.workedSeconds == 0)
        d.work(minute)
        #expect(d.tracker.workedSeconds == minute)
    }

    @Test func shortSleepGapIsNotABreak() {
        var d = Driver()
        d.work(40 * minute)
        d.now += 2 * minute
        let r1 = d.tracker.sample(now: d.now, idleSeconds: 1)
        #expect(r1.isEmpty)
        #expect(d.tracker.workedSeconds == 42 * minute)
    }

    @Test func screenLockLongerThanABreakCounts() {
        var d = Driver()
        d.work(40 * minute)
        d.tracker.awayBegan(at: d.now)
        // Samples keep coming (the timer runs while locked), and a stray input event
        // (mouse bump) keeps idle low: still a break once the lock lasts 5 minutes.
        var events: [BreakEvent] = []
        for _ in 0..<24 {
            d.now += 15
            events += d.tracker.sample(now: d.now, idleSeconds: 50)
        }
        #expect(events == [.breakDetected(seconds: 5 * minute)])
        #expect(d.tracker.workedSeconds == 0)
        let r2 = d.tracker.awayEnded(at: d.now)
        #expect(r2.isEmpty)   // already counted
        #expect(d.tracker.awaySince == nil)
        d.work(minute)
        #expect(d.tracker.workedSeconds == minute)
    }

    @Test func lockWithoutSamplesCountsOnUnlock() {
        var d = Driver()
        d.work(40 * minute)
        d.tracker.awayBegan(at: d.now)
        d.now += 8 * minute
        let r3 = d.tracker.awayEnded(at: d.now)
        #expect(r3 == [.breakDetected(seconds: 8 * minute)])
        #expect(d.tracker.workedSeconds == 0)
    }

    @Test func shortLockPausesButIsNotABreak() {
        var d = Driver()
        d.work(40 * minute)
        d.tracker.awayBegan(at: d.now)
        d.work(2 * minute)                               // samples while locked, idle 0
        #expect(d.tracker.workedSeconds == 40 * minute)  // not credited
        let r4 = d.tracker.awayEnded(at: d.now)
        #expect(r4.isEmpty)
        d.work(minute)
        #expect(d.tracker.workedSeconds == 41 * minute)
    }

    @Test func shortLockWithoutSamplesIsNotCredited() {
        var d = Driver()
        d.work(40 * minute)
        d.tracker.awayBegan(at: d.now)
        d.now += 2 * minute
        let r5 = d.tracker.awayEnded(at: d.now)
        #expect(r5.isEmpty)
        d.work(15)
        #expect(d.tracker.workedSeconds == 40 * minute + 15)
    }

    @Test func awayEndedWithoutBeganIsHarmless() {
        var d = Driver()
        d.work(minute)
        let r6 = d.tracker.awayEnded(at: d.now)
        #expect(r6.isEmpty)
        #expect(d.tracker.workedSeconds == minute)
    }

    @Test func firstSampleWhileLongIdleIsABreak() {
        var t = BreakTracker(calendar: utc, now: t0)
        let r7 = t.sample(now: t0, idleSeconds: 30 * minute)
        #expect(r7.count == 1)
        #expect(t.workedSeconds == 0)
    }
}

@Suite struct NudgeTests {
    @Test func breakNudgesAtWorkLength() {
        var d = Driver()
        d.work(50 * minute - 15)
        let r8 = d.nudges()
        #expect(r8.isEmpty)
        #expect(!d.tracker.breakDue(now: d.now))
        d.work(15)
        #expect(d.tracker.breakDue(now: d.now))
        let r9 = d.nudges()
        #expect(r9 == [.breakTime])
        #expect(d.tracker.phase(now: d.now) == .breakDue)
    }

    @Test func renudgeSpacing() {
        var d = Driver(BreakSettings(waterEnabled: false))   // break only
        d.work(50 * minute)
        let r10 = d.nudges()
        #expect(r10 == [.breakTime])
        d.work(15)
        let r11 = d.nudges()
        #expect(r11.isEmpty)           // still due, but just nudged
        #expect(d.tracker.breakDue(now: d.now))
        d.work(10 * minute - 30)
        let r12 = d.nudges()
        #expect(r12.isEmpty)
        d.work(15)
        let r13 = d.nudges()
        #expect(r13 == [.breakTime])   // exactly renudgeMinutes later
        d.work(9 * minute)
        let r14 = d.nudges()
        #expect(r14.isEmpty)
    }

    @Test func renudgeFollowsTheSetting() {
        var d = Driver(BreakSettings(renudgeMinutes: 3))
        d.work(50 * minute)
        let r15 = d.nudges()
        #expect(r15 == [.breakTime])
        d.work(3 * minute)
        let r16 = d.nudges()
        #expect(r16 == [.breakTime])
    }

    @Test func aDetectedBreakClearsTheReminder() {
        var d = Driver()
        d.work(55 * minute)
        let r17 = d.nudges()
        #expect(r17 == [.breakTime])
        d.idle(5 * minute)
        #expect(!d.tracker.breakDue(now: d.now))
        d.work(minute)
        let r18 = d.nudges()
        #expect(r18.isEmpty)
        #expect(d.tracker.nextBreakNudge(now: d.now) == d.now + 49 * minute)
    }

    @Test func tookBreakClearsTheReminder() {
        var d = Driver(BreakSettings(waterEnabled: false))   // break only
        d.work(55 * minute)
        _ = d.nudges()
        d.tracker.tookBreak(now: d.now)
        #expect(d.tracker.workedSeconds == 0)
        #expect(!d.tracker.breakDue(now: d.now))
        #expect(d.tracker.lastBreakAt == d.now)
        d.work(50 * minute)
        let r19 = d.nudges()
        #expect(r19 == [.breakTime])   // a new cycle nudges at once, not after renudge spacing
    }

    @Test func snoozeHidesThenNudgesWhenItEnds() {
        var d = Driver(BreakSettings(waterEnabled: false))   // break only
        d.work(50 * minute)
        let r20 = d.nudges()
        #expect(r20 == [.breakTime])
        d.tracker.snooze(now: d.now)
        #expect(!d.tracker.breakDue(now: d.now))
        #expect(d.tracker.phase(now: d.now) == .snoozed)
        #expect(d.tracker.nextBreakNudge(now: d.now) == d.now + 10 * minute)
        d.work(10 * minute - 15)
        let r21 = d.nudges()
        #expect(r21.isEmpty)
        d.work(15)
        #expect(d.tracker.breakDue(now: d.now))
        let r22 = d.nudges()
        #expect(r22 == [.breakTime])
    }

    @Test func aBreakDuringSnoozeEndsIt() {
        var d = Driver()
        d.work(50 * minute)
        d.tracker.snooze(now: d.now)
        d.idle(6 * minute)
        #expect(d.tracker.snoozedUntil == nil)
        #expect(d.tracker.workedSeconds == 0)
    }

    @Test func quietDefersWithoutConsumingTheNudge() {
        var d = Driver()
        d.work(50 * minute)
        let r23 = d.nudges(quiet: true)
        #expect(r23.isEmpty)
        #expect(d.tracker.deferred == [.breakTime])
        #expect(d.tracker.breakNudgedAt == nil)
        #expect(d.tracker.breakDue(now: d.now))        // the sign still shows
        d.work(30)
        let r24 = d.nudges(quiet: true)
        #expect(r24.isEmpty)
        let r25 = d.nudges(quiet: false)
        #expect(r25 == [.breakTime]) // fires as soon as quiet ends
        #expect(d.tracker.deferred.isEmpty)
    }

    @Test func idleUserIsNotNudgedUntilBack() {
        var d = Driver()
        d.work(50 * minute - 15)
        d.idle(2 * minute)               // crossed 50 min in the first idle samples, then away
        #expect(d.tracker.breakOverdue)
        let r26 = d.nudges()
        #expect(r26.isEmpty)
        #expect(d.tracker.deferred == [.breakTime])
        d.work(15)
        let r27 = d.nudges()
        #expect(r27 == [.breakTime])
    }

    @Test func breakDisabledNeverNudges() {
        var d = Driver(BreakSettings(breakEnabled: false))
        d.work(3 * 3600)
        let r28 = d.nudges()
        #expect(!r28.contains(.breakTime))
        #expect(d.tracker.nextBreakNudge(now: d.now) == nil)
        #expect(d.tracker.breakProgress == 0)
    }

    @Test func nextBreakNudgeCountsDown() {
        var d = Driver()
        #expect(d.tracker.nextBreakNudge(now: d.now) == d.now + 50 * minute)
        d.work(20 * minute)
        #expect(d.tracker.nextBreakNudge(now: d.now) == d.now + 30 * minute)
        #expect(abs(d.tracker.breakProgress - 0.4) < 1e-9)
        d.work(30 * minute)
        #expect(d.tracker.nextBreakNudge(now: d.now) == d.now)
        _ = d.nudges()
        #expect(d.tracker.nextBreakNudge(now: d.now) == d.now + 10 * minute)
    }

    @Test func clockBackwardsDoesNotBlockRenudge() {
        var d = Driver()
        d.work(50 * minute)
        _ = d.nudges()
        d.now -= 3600
        d.tracker.sample(now: d.now, idleSeconds: 0)
        let r29 = d.nudges()
        #expect(r29 == [.breakTime])
    }
}

@Suite struct WaterTests {
    @Test func waterNudgesAfterIntervalOfPresence() {
        var d = Driver(BreakSettings(breakEnabled: false))
        d.work(60 * minute - 15)
        let r30 = d.nudges()
        #expect(r30.isEmpty)
        d.work(15)
        let r31 = d.nudges()
        #expect(r31 == [.water])
        #expect(d.tracker.waterDue(now: d.now))
    }

    @Test func timeAwayDoesNotCount() {
        var d = Driver(BreakSettings(breakEnabled: false))
        d.work(40 * minute)
        d.idle(2 * 3600)                  // away two hours (wall clock)
        #expect(d.tracker.presenceSeconds == 40 * minute + 45)
        let r32 = d.nudges()
        #expect(r32.isEmpty)
        d.work(20 * minute - 45)
        let r33 = d.nudges()
        #expect(r33 == [.water])
    }

    @Test func sleepDoesNotCountAsPresence() {
        var d = Driver(BreakSettings(breakEnabled: false))
        d.work(30 * minute)
        d.now += 3 * 3600
        d.tracker.sample(now: d.now, idleSeconds: 0)
        #expect(d.tracker.presenceSeconds == 30 * minute)
    }

    @Test func drankResetsAndCounts() {
        var d = Driver()
        d.work(60 * minute)
        let r34 = d.nudges()
        #expect(r34.contains(.water))
        let r35 = d.tracker.drank(now: d.now)
        #expect(r35 == 1)
        #expect(d.tracker.presenceSeconds == 0)
        #expect(!d.tracker.waterDue(now: d.now))
        #expect(d.tracker.nextWaterNudge(now: d.now) == d.now + 60 * minute)
        let r36 = d.tracker.drank(now: d.now)
        #expect(r36 == 2)
        #expect(d.tracker.glasses == 2)
    }

    @Test func waterRenudgeSpacing() {
        var d = Driver(BreakSettings(breakEnabled: false, renudgeMinutes: 5))
        d.work(60 * minute)
        let r37 = d.nudges()
        #expect(r37 == [.water])
        d.work(4 * minute)
        let r38 = d.nudges()
        #expect(r38.isEmpty)
        d.work(minute)
        let r39 = d.nudges()
        #expect(r39 == [.water])
    }

    @Test func bothDueTogether() {
        var d = Driver(BreakSettings(workMinutes: 60, waterIntervalMinutes: 60))
        d.work(60 * minute)
        let r40 = d.nudges()
        #expect(r40 == [.breakTime, .water])
    }

    @Test func waterDisabled() {
        var d = Driver(BreakSettings(breakEnabled: false, waterEnabled: false))
        d.work(5 * 3600)
        let r41 = d.nudges()
        #expect(r41.isEmpty)
        #expect(d.tracker.nextWaterNudge(now: d.now) == nil)
    }

    @Test func countIsCapped() {
        var d = Driver()
        for _ in 0..<150 { d.tracker.drank(now: d.now) }
        #expect(d.tracker.glasses == BreakTuning.maxGlasses)
    }
}

@Suite struct MidnightTests {
    /// 2026-12-09 23:50 UTC.
    let lateEvening = Date(timeIntervalSince1970: 1_796_860_200)

    @Test func dayKeyUsesTheInjectedCalendar() {
        #expect(BreakTracker.dayKey(t0, utc) == "2026-12-09")
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        #expect(BreakTracker.dayKey(lateEvening, tokyo) == "2026-12-10")
    }

    @Test func countResetsAtLocalMidnight() {
        var d = Driver(start: lateEvening, glasses: 5, glassesDay: "2026-12-09")
        #expect(d.tracker.glasses == 5)
        d.work(5 * minute)
        #expect(d.tracker.glasses == 5)
        let events = d.work(10 * minute)
        #expect(events.contains(.newDay))
        #expect(d.tracker.glasses == 0)
        #expect(d.tracker.day == "2026-12-10")
        #expect(d.tracker.presenceSeconds < 10 * minute)  // the water interval restarted too
    }

    @Test func staleSavedCountIsDropped() {
        let t = BreakTracker(calendar: utc, now: t0, glasses: 6, glassesDay: "2026-12-08")
        #expect(t.glasses == 0)
        #expect(t.day == "2026-12-09")
    }

    @Test func drankAfterMidnightStartsTheNewDay() {
        var t = BreakTracker(calendar: utc, now: lateEvening, glasses: 7, glassesDay: "2026-12-09")
        let r42 = t.drank(now: lateEvening + 20 * minute)
        #expect(r42 == 1)
        #expect(t.day == "2026-12-10")
    }

    @Test func refreshDayWithoutSamples() {
        var t = BreakTracker(calendar: utc, now: lateEvening, glasses: 3, glassesDay: "2026-12-09")
        let r43 = t.refreshDay(now: lateEvening + 5 * minute)
        #expect(!r43)
        let r44 = t.refreshDay(now: lateEvening + 15 * minute)
        #expect(r44)
        #expect(t.glasses == 0)
    }

    @Test func midnightDoesNotResetWorkTime() {
        var d = Driver(start: lateEvening)
        d.work(30 * minute)
        #expect(d.tracker.workedSeconds == 30 * minute)
    }
}

@Suite struct PauseTests {
    @Test func pauseSilencesThenResumesAfterAnHour() {
        var d = Driver()
        d.work(50 * minute)
        d.tracker.pause(now: d.now)
        let r45 = d.nudges()
        #expect(r45.isEmpty)
        #expect(!d.tracker.breakDue(now: d.now))
        #expect(d.tracker.phase(now: d.now) == .paused)
        d.work(30 * minute)
        #expect(d.tracker.workedSeconds == 80 * minute)  // still tracked
        #expect(d.tracker.nextBreakNudge(now: d.now) == d.tracker.pausedUntil)
        d.work(30 * minute)
        #expect(!d.tracker.isPaused(now: d.now))
        let r46 = d.nudges()
        #expect(r46 == [.breakTime, .water])
    }

    @Test func resumeEndsThePauseAtOnce() {
        var d = Driver()
        d.work(50 * minute)
        d.tracker.pause(now: d.now)
        d.tracker.resume()
        #expect(d.tracker.pausedUntil == nil)
        let r47 = d.nudges()
        #expect(r47 == [.breakTime])
    }

    @Test func pauseHidesWater() {
        var d = Driver(BreakSettings(breakEnabled: false))
        d.work(60 * minute)
        d.tracker.pause(now: d.now)
        #expect(!d.tracker.waterDue(now: d.now))
        #expect(d.tracker.nextWaterNudge(now: d.now) == d.now + 3600)
    }

    @Test func forceDueClearsPauseAndSpacing() {
        var d = Driver()
        d.work(minute)
        d.tracker.pause(now: d.now)
        d.tracker.forceDue(.breakTime)
        let r48 = d.nudges()
        #expect(r48 == [.breakTime])
        d.tracker.forceDue(.breakTime)
        let r49 = d.nudges()
        #expect(r49 == [.breakTime])
        d.tracker.forceDue(.water)
        let r50 = d.nudges()
        #expect(r50 == [.water])
    }
}

@Suite struct SettingsTests {
    @Test func defaults() {
        let d = ConfigDocument.parse("{}")
        let s = BreakSettings.read(d.root)
        #expect(s == BreakSettings())
        #expect(s.workMinutes == 50 && s.breakMinutes == 5 && s.renudgeMinutes == 10)
        #expect(s.waterIntervalMinutes == 60 && s.dailyGoal == 8)
        #expect(s.breakEnabled && s.waterEnabled)
        #expect(d.issues.isEmpty)
    }

    @Test func valuesAreClampedWithWarnings() {
        let d = ConfigDocument.parse(#"""
        {"workMinutes": 5, "breakMinutes": 99, "renudgeMinutes": 0, "waterIntervalMinutes": 1000, "dailyGoal": 50}
        """#)
        let s = BreakSettings.read(d.root)
        #expect(s.workMinutes == 10)
        #expect(s.breakMinutes == 30)
        #expect(s.renudgeMinutes == 1)
        #expect(s.waterIntervalMinutes == 240)
        #expect(s.dailyGoal == 20)
        #expect(d.issues.count == 5)
    }

    @Test func upperAndLowerBounds() {
        let s = BreakSettings.read(ConfigDocument.parse(#"""
        {"workMinutes": 1000, "breakMinutes": 0, "renudgeMinutes": 61, "waterIntervalMinutes": 2, "dailyGoal": 0}
        """#).root)
        #expect(s.workMinutes == 180 && s.breakMinutes == 1 && s.renudgeMinutes == 60)
        #expect(s.waterIntervalMinutes == 15 && s.dailyGoal == 1)
    }

    @Test func wrongTypesFallBackToDefaults() {
        let d = ConfigDocument.parse(#"{"workMinutes": "lots", "waterEnabled": 3, "breakEnabled": false}"#)
        let s = BreakSettings.read(d.root)
        #expect(s.workMinutes == 50)
        #expect(s.waterEnabled)
        #expect(!s.breakEnabled)
        #expect(d.issues.count == 2)
    }

    @Test func codeBuiltSettingsAreClampedByTheTracker() {
        var t = BreakTracker(settings: BreakSettings(workMinutes: 1, breakMinutes: 0, renudgeMinutes: 500,
                                                     waterIntervalMinutes: 0, dailyGoal: 99),
                             calendar: utc, now: t0)
        #expect(t.settings.workMinutes == 10 && t.settings.breakMinutes == 1 && t.settings.renudgeMinutes == 60)
        #expect(t.settings.waterIntervalMinutes == 15 && t.settings.dailyGoal == 20)
        t.apply(BreakSettings(workMinutes: 999))
        #expect(t.settings.workMinutes == 180)
    }

    @Test func liveSettingChangeAppliesToAccumulatedTime() {
        var d = Driver()
        d.work(30 * minute)
        let r51 = d.nudges()
        #expect(r51.isEmpty)
        d.tracker.apply(BreakSettings(workMinutes: 25))
        let r52 = d.nudges()
        #expect(r52 == [.breakTime])
    }
}

@Suite struct StoreTests {
    func tempPath() -> String {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("breakcore-tests-\(UUID().uuidString)")
        return (dir as NSString).appendingPathComponent("water.json")
    }

    @Test func roundTripAt0600() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let store = WaterLogStore(path: path)
        #expect(store.load() == nil)
        try store.save(.init(day: "2026-12-09", glasses: 3))
        #expect(store.load() == .init(day: "2026-12-09", glasses: 3))
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try store.save(.init(day: "2026-12-10", glasses: 1))
        #expect(store.load()?.glasses == 1)
    }

    @Test func garbageAndOutOfRangeValues() throws {
        let path = tempPath()
        let dir = (path as NSString).deletingLastPathComponent
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: URL(fileURLWithPath: path))
        #expect(WaterLogStore(path: path).load() == nil)
        try Data(#"{"version":1,"day":"2026-12-09","glasses":-4}"#.utf8).write(to: URL(fileURLWithPath: path))
        #expect(WaterLogStore(path: path).load()?.glasses == 0)
        try Data(#"{"version":2,"day":"2026-12-09","glasses":4}"#.utf8).write(to: URL(fileURLWithPath: path))
        #expect(WaterLogStore(path: path).load() == nil)
    }
}
