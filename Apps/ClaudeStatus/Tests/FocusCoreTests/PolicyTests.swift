import BarConfig
import Foundation
import Testing
@testable import FocusCore

private let t0 = Date(timeIntervalSince1970: 1_765_200_000)

@Suite struct PolicyTests {
    func decide(playing: Bool = true, meeting: Bool = false, permission: Bool = false, dip: Bool = false,
                previous: FocusState = .playing) -> FocusOutput {
        FocusPolicy.decide(FocusInputs(userPlaying: playing, volume: 0.8, inMeeting: meeting,
                                       permissionPending: permission, dipping: dip), previous: previous)
    }

    @Test func precedence() {
        // stopped by user > paused for meeting > ducked for Claude > dip > normal
        #expect(decide(playing: false, meeting: true, permission: true, dip: true).state == .stopped)
        #expect(decide(meeting: true, permission: true, dip: true).state == .pausedForMeeting)
        #expect(decide(permission: true, dip: true).state == .ducked)
        #expect(decide(dip: true).state == .dipping)
        #expect(decide().state == .playing)
    }

    @Test func gains() {
        let full = FocusPolicy.gain(forVolume: 0.8)
        #expect(abs(full - 0.64) < 1e-6)
        #expect(decide().targetGain == full)
        #expect(decide(permission: true).targetGain == full * FocusTuning.duckRatio)
        #expect(decide(dip: true).targetGain == full * FocusTuning.dipRatio)
        #expect(decide(meeting: true).targetGain == 0)
        #expect(decide(playing: false).targetGain == 0)
    }

    @Test func neverRaisesWhatTheUserDidNotStart() {
        for meeting in [false, true] {
            for permission in [false, true] {
                for dip in [false, true] {
                    #expect(decide(playing: false, meeting: meeting, permission: permission, dip: dip).targetGain == 0)
                }
            }
        }
    }

    @Test func fades() {
        #expect(decide(previous: .stopped).fadeSeconds == FocusTuning.fadeInSeconds)
        #expect(decide(previous: .pausedForMeeting).fadeSeconds == FocusTuning.fadeInSeconds)
        #expect(decide(previous: .dipping).fadeSeconds == FocusTuning.dipUpSeconds)
        let timerEnd = FocusPolicy.decide(FocusInputs(userPlaying: false, volume: 1, stopFadeSeconds: FocusTuning.timerEndFadeSeconds),
                                          previous: .playing)
        #expect(timerEnd.fadeSeconds == FocusTuning.timerEndFadeSeconds)
    }

    @Test func volumeIsClamped() {
        #expect(FocusPolicy.gain(forVolume: -1) == 0)
        #expect(FocusPolicy.gain(forVolume: 2) == 1)
    }
}

@Suite struct DipTests {
    @Test func dipIsBriefAndRateLimited() {
        var d = DipCue()
        #expect(!d.isDipping(now: t0))
        let first = d.trigger(now: t0)
        #expect(first)
        #expect(d.isDipping(now: t0.addingTimeInterval(0.1)))
        #expect(!d.isDipping(now: t0.addingTimeInterval(DipCue.duration + 0.01)))
        let tooSoon = d.trigger(now: t0.addingTimeInterval(1))     // within dipMinInterval
        #expect(!tooSoon)
        let later = d.trigger(now: t0.addingTimeInterval(FocusTuning.dipMinInterval + 0.1))
        #expect(later)
    }
}

@Suite struct MeetingTests {
    @Test func pausesAtOnceResumesAfterDelay() {
        var m = MeetingDetector(resumeDelay: 4)
        #expect(!m.inMeeting(now: t0))
        m.update(micRunning: true, now: t0)
        #expect(m.inMeeting(now: t0))
        m.update(micRunning: false, now: t0.addingTimeInterval(60))
        #expect(m.inMeeting(now: t0.addingTimeInterval(62)))
        #expect(m.resumeAt(now: t0.addingTimeInterval(62)) == t0.addingTimeInterval(64))
        #expect(!m.inMeeting(now: t0.addingTimeInterval(64.1)))
        #expect(m.resumeAt(now: t0.addingTimeInterval(65)) == nil)
    }

    @Test func micFlickerExtendsThePause() {
        var m = MeetingDetector(resumeDelay: 4)
        m.update(micRunning: true, now: t0)
        m.update(micRunning: false, now: t0.addingTimeInterval(1))
        m.update(micRunning: true, now: t0.addingTimeInterval(3))
        m.update(micRunning: false, now: t0.addingTimeInterval(5))
        #expect(m.inMeeting(now: t0.addingTimeInterval(8)))
        #expect(!m.inMeeting(now: t0.addingTimeInterval(9.1)))
    }
}

@Suite struct TimerTests {
    @Test func drainsAndExpires() {
        var t = FocusTimer()
        #expect(t.remaining(now: t0) == nil && t.progress(now: t0) == nil && !t.isExpired(now: t0))
        t.start(minutes: 25, now: t0)
        #expect(t.remaining(now: t0) == 1500)
        #expect(t.progress(now: t0) == 1)
        #expect(t.progress(now: t0.addingTimeInterval(750)) == 0.5)
        #expect(!t.isExpired(now: t0.addingTimeInterval(1499)))
        #expect(t.isExpired(now: t0.addingTimeInterval(1500)))
        #expect(t.remaining(now: t0.addingTimeInterval(9999)) == 0)
        t.cancel()
        #expect(!t.isRunning)
    }

    @Test func restartAndFormat() {
        var t = FocusTimer()
        t.start(minutes: 50, now: t0)
        t.start(minutes: 90, now: t0.addingTimeInterval(100))
        #expect(t.remaining(now: t0.addingTimeInterval(100)) == 5400)
        #expect(FocusTimer.format(1500) == "25:00")
        #expect(FocusTimer.format(59.2) == "1:00")
        #expect(FocusTimer.format(5400) == "1:30:00")
        #expect(FocusTimer.compact(1499) == "25m")
        #expect(FocusTimer.compact(45) == "45s")
        #expect(FocusTimer.choices == [25, 50, 90])
    }
}

@Suite struct PrefsTests {
    @Test func roundTripPermissionsAndDefaults() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FocusPrefsStore(path: dir.appendingPathComponent("focus.json").path)
        #expect(store.load() == FocusPrefs())
        try store.save(FocusPrefs(volume: 0.3, sound: .brown))
        #expect(store.load() == FocusPrefs(volume: 0.3, sound: .brown))
        let attrs = try FileManager.default.attributesOfItem(atPath: store.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try Data("{\"volume\": 7, \"sound\": \"brown\"}".utf8).write(to: URL(fileURLWithPath: store.path))
        #expect(store.load().volume == 1)
        try Data("garbage".utf8).write(to: URL(fileURLWithPath: store.path))
        #expect(store.load() == FocusPrefs())
    }

    @Test func prefsNeverContainPlayingState() throws {
        let json = String(decoding: try JSONEncoder().encode(FocusPrefs()), as: UTF8.self)
        #expect(!json.contains("play"))
    }
}

@Suite struct FocusSettingsTests {
    @Test func defaultsMatchTheTuning() {
        let d = ConfigDocument.empty()
        let s = FocusSettings.read(d.root)
        #expect(s == FocusSettings())
        #expect(s.duckRatio == FocusTuning.duckRatio && s.dipRatio == FocusTuning.dipRatio)
        #expect(s.timerPresets == FocusTimer.choices)
        #expect(s.hotKey?.description == "⌃⌥⌘N")
        #expect(d.issues.isEmpty)
    }

    @Test func ratiosNeverRaiseTheLevel() {
        let d = ConfigDocument.parse(#"{"duckRatio": 3, "dipRatio": -1, "meetingResumeDelaySeconds": 9999}"#)
        let s = FocusSettings.read(d.root)
        #expect(s.duckRatio == 0.9 && s.dipRatio == 0)
        #expect(s.meetingResumeDelay == 120)
    }

    @Test func presetsAreWholeSortedAndUnique() {
        let s = FocusSettings.read(ConfigDocument.parse(#"{"timerPresetsMinutes": [90, 15.4, 15, 45]}"#).root)
        #expect(s.timerPresets == [15, 45, 90])
    }

    @Test func policyUsesTheConfiguredRatios() {
        let full = FocusPolicy.gain(forVolume: 0.8)
        let ducked = FocusPolicy.decide(FocusInputs(userPlaying: true, volume: 0.8, permissionPending: true, duckRatio: 0.5), previous: .playing)
        #expect(ducked.targetGain == full * 0.5)
        let dip = FocusPolicy.decide(FocusInputs(userPlaying: true, volume: 0.8, dipping: true, dipRatio: 0.1), previous: .playing)
        #expect(dip.targetGain == full * 0.1)
        // Out-of-range ratios passed directly are still capped at the user's level.
        let odd = FocusPolicy.decide(FocusInputs(userPlaying: true, volume: 0.8, permissionPending: true, duckRatio: 7), previous: .playing)
        #expect(odd.targetGain == full)
    }
}
