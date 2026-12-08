import Foundation

/// Tunables. Ratios are multipliers of the user's level; times are seconds.
public enum FocusTuning {
    /// Level while a permission request is pending.
    public static let duckRatio: Float = 0.25
    /// Depth of the "turn finished" cue.
    public static let dipRatio: Float = 0.3
    public static let dipDownSeconds = 0.25
    public static let dipHoldSeconds = 0.6
    public static let dipUpSeconds = 0.8
    /// Minimum gap between two cues (several sessions finishing together → one dip).
    public static let dipMinInterval = 3.0
    public static let fadeInSeconds = 1.5
    public static let fadeOutSeconds = 1.5
    public static let duckFadeSeconds = 0.6
    public static let meetingFadeSeconds = 0.8
    /// Fade when a timer runs out.
    public static let timerEndFadeSeconds = 5.0
    /// Resume this long after the microphone stops being used.
    public static let meetingResumeDelay = 4.0
}

/// Highest-precedence first: stopped by user > paused for meeting > ducked for Claude > normal.
public enum FocusState: String, Codable, Sendable {
    case stopped
    case pausedForMeeting = "paused-for-meeting"
    case ducked
    case dipping          // brief "turn finished" cue (only from playing)
    case playing
}

public struct FocusInputs: Equatable, Sendable {
    public var userPlaying: Bool
    /// 0...1, the player's own level.
    public var volume: Double
    public var inMeeting: Bool
    public var permissionPending: Bool
    public var dipping: Bool
    /// Fade used when the user (or the timer) stopped playback.
    public var stopFadeSeconds: Double
    /// Level while ducked / during the cue (× the user's level; config may change them).
    public var duckRatio: Float
    public var dipRatio: Float

    public init(userPlaying: Bool, volume: Double, inMeeting: Bool = false, permissionPending: Bool = false,
                dipping: Bool = false, stopFadeSeconds: Double = FocusTuning.fadeOutSeconds,
                duckRatio: Float = FocusTuning.duckRatio, dipRatio: Float = FocusTuning.dipRatio) {
        self.userPlaying = userPlaying; self.volume = volume; self.inMeeting = inMeeting
        self.permissionPending = permissionPending; self.dipping = dipping; self.stopFadeSeconds = stopFadeSeconds
        self.duckRatio = duckRatio; self.dipRatio = dipRatio
    }
}

public struct FocusOutput: Equatable, Sendable {
    public var state: FocusState
    public var targetGain: Float
    public var fadeSeconds: Double
}

public enum FocusPolicy {
    /// Perceptual volume curve: slider position → linear gain.
    public static func gain(forVolume v: Double) -> Float {
        let c = Float(max(0, min(1, v)))
        return c * c
    }

    /// Maps the inputs to a state and target gain. Never raises anything the user did
    /// not start: if `userPlaying` is false the target is always 0.
    public static func decide(_ i: FocusInputs, previous: FocusState) -> FocusOutput {
        let full = gain(forVolume: i.volume)
        if !i.userPlaying { return FocusOutput(state: .stopped, targetGain: 0, fadeSeconds: i.stopFadeSeconds) }
        if i.inMeeting { return FocusOutput(state: .pausedForMeeting, targetGain: 0, fadeSeconds: FocusTuning.meetingFadeSeconds) }
        if i.permissionPending {
            return FocusOutput(state: .ducked, targetGain: full * min(1, max(0, i.duckRatio)), fadeSeconds: FocusTuning.duckFadeSeconds)
        }
        if i.dipping {
            return FocusOutput(state: .dipping, targetGain: full * min(1, max(0, i.dipRatio)), fadeSeconds: FocusTuning.dipDownSeconds)
        }
        let fade: Double
        switch previous {
        case .stopped, .pausedForMeeting: fade = FocusTuning.fadeInSeconds
        case .dipping: fade = FocusTuning.dipUpSeconds
        case .ducked, .playing: fade = FocusTuning.duckFadeSeconds
        }
        return FocusOutput(state: .playing, targetGain: full, fadeSeconds: fade)
    }
}

/// The brief "a session finished its turn" cue.
public struct DipCue: Equatable, Sendable {
    public private(set) var startedAt: Date?

    public init() {}

    public static var duration: TimeInterval { FocusTuning.dipDownSeconds + FocusTuning.dipHoldSeconds }

    /// Starts a cue unless one started within `dipMinInterval`. Returns whether it started.
    @discardableResult
    public mutating func trigger(now: Date) -> Bool {
        if let s = startedAt, now.timeIntervalSince(s) < FocusTuning.dipMinInterval { return false }
        startedAt = now
        return true
    }

    /// True during the down + hold phase; the policy then ramps back up over dipUpSeconds.
    public func isDipping(now: Date) -> Bool {
        guard let s = startedAt else { return false }
        let e = now.timeIntervalSince(s)
        return e >= 0 && e < Self.duration
    }

    public mutating func cancel() { startedAt = nil }
}

/// Debounces the "microphone in use" signal: pause at once, resume a few seconds
/// after the microphone stops.
public struct MeetingDetector: Equatable, Sendable {
    public private(set) var micRunning = false
    private var stoppedAt: Date?
    public var resumeDelay: TimeInterval

    public init(resumeDelay: TimeInterval = FocusTuning.meetingResumeDelay) { self.resumeDelay = resumeDelay }

    public mutating func update(micRunning running: Bool, now: Date) {
        if micRunning && !running { stoppedAt = now }
        if running { stoppedAt = nil }
        micRunning = running
    }

    public func inMeeting(now: Date) -> Bool {
        if micRunning { return true }
        guard let s = stoppedAt else { return false }
        return now.timeIntervalSince(s) < resumeDelay
    }

    /// When the debounce ends (for scheduling a re-check), if pending.
    public func resumeAt(now: Date) -> Date? {
        guard !micRunning, let s = stoppedAt, now.timeIntervalSince(s) < resumeDelay else { return nil }
        return s.addingTimeInterval(resumeDelay)
    }
}

/// Session timer. Counts wall-clock time, including while paused for a meeting.
public struct FocusTimer: Equatable, Sendable {
    /// Default timer choices (config: `segments.focus.timerPresetsMinutes`).
    public static let choices = [25, 50, 90]
    public private(set) var duration: TimeInterval?
    public private(set) var startedAt: Date?

    public init() {}

    public var isRunning: Bool { duration != nil }
    public var minutes: Double? { duration.map { $0 / 60 } }

    public mutating func start(minutes: Double, now: Date) {
        duration = max(1, minutes * 60)
        startedAt = now
    }

    public mutating func cancel() { duration = nil; startedAt = nil }

    public func remaining(now: Date) -> TimeInterval? {
        guard let d = duration, let s = startedAt else { return nil }
        return max(0, d - now.timeIntervalSince(s))
    }

    /// 1 at the start, draining to 0.
    public func progress(now: Date) -> Double? {
        guard let d = duration, let r = remaining(now: now) else { return nil }
        return r / d
    }

    public func isExpired(now: Date) -> Bool { remaining(now: now) == 0 }

    /// "24:59", or "1:29:59" for long timers.
    public static func format(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Compact form for the sessions bar / Control Strip: "24m", then "45s".
    public static func compact(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return s >= 60 ? "\(Int((Double(s) / 60).rounded(.up)))m" : "\(s)s"
    }
}

/// Persisted preferences (never "playing": nothing autoplays).
public struct FocusPrefs: Codable, Equatable, Sendable {
    public var volume: Double
    public var sound: NoiseKind
    public init(volume: Double = 0.5, sound: NoiseKind = .pink) { self.volume = volume; self.sound = sound }
}

public struct FocusPrefsStore: Sendable {
    public let path: String
    public init(path: String) { self.path = path }

    public func load() -> FocusPrefs {
        guard let d = FileManager.default.contents(atPath: path),
              var p = try? JSONDecoder().decode(FocusPrefs.self, from: d) else { return FocusPrefs() }
        p.volume = max(0, min(1, p.volume.isFinite ? p.volume : 0.5))
        return p
    }

    public func save(_ p: FocusPrefs) throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(p)
        let tmp = path + ".tmp-\(getpid())"
        unlink(tmp)
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let ok = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) == $0.count }
        close(fd)
        guard ok, rename(tmp, path) == 0 else { unlink(tmp); throw CocoaError(.fileWriteUnknown) }
    }
}

/// Debug status (no user content involved).
public struct FocusSnapshot: Codable, Equatable, Sendable {
    public var state: FocusState
    public var userPlaying: Bool
    public var sound: NoiseKind
    public var volume: Double
    public var timerMinutes: Double?
    public var remainingSeconds: Double?
    public var inMeeting: Bool
    public var micSource: String          // "core-audio" | "simulated"
    public var micRunningReal: Bool?
    public var micNote: String?
    public var permissionPending: Bool
    public var targetGain: Float
    public var currentGain: Float
    public var generatedRMS: Float
    public var outputPeak: Float
    public var engineRunning: Bool
    public var silent: Bool
    public var focusModeShown: Bool
    public var lastEvent: String?

    public init(state: FocusState, userPlaying: Bool, sound: NoiseKind, volume: Double, timerMinutes: Double?,
                remainingSeconds: Double?, inMeeting: Bool, micSource: String, micRunningReal: Bool?, micNote: String?,
                permissionPending: Bool, targetGain: Float, currentGain: Float, generatedRMS: Float, outputPeak: Float,
                engineRunning: Bool, silent: Bool, focusModeShown: Bool, lastEvent: String?) {
        self.state = state; self.userPlaying = userPlaying; self.sound = sound; self.volume = volume
        self.timerMinutes = timerMinutes; self.remainingSeconds = remainingSeconds; self.inMeeting = inMeeting
        self.micSource = micSource; self.micRunningReal = micRunningReal; self.micNote = micNote
        self.permissionPending = permissionPending; self.targetGain = targetGain; self.currentGain = currentGain
        self.generatedRMS = generatedRMS; self.outputPeak = outputPeak; self.engineRunning = engineRunning
        self.silent = silent; self.focusModeShown = focusModeShown; self.lastEvent = lastEvent
    }
}
