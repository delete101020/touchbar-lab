import BarConfig
import Foundation

/// Fixed tunables (not in the config file). Times are seconds.
public enum BreakTuning {
    /// How often the app samples the idle time.
    public static let sampleInterval: TimeInterval = 15
    /// An idle gap shorter than this still counts as working (reading, thinking).
    public static let shortIdle: TimeInterval = 60
    /// "Snooze 10 min".
    public static let snoozeSeconds: TimeInterval = 10 * 60
    /// "Pause reminders 1 h".
    public static let pauseSeconds: TimeInterval = 60 * 60
    /// A nudge held back by a permission request fires this long after it is answered.
    public static let afterPermissionDelay: TimeInterval = 3
    /// Upper bound for the glass count (the bar shows it as `n/goal`).
    public static let maxGlasses = 99
}

/// `segments.breaks` in the config file (`enabled` is read by the host).
public struct BreakSettings: Codable, Equatable, Sendable {
    public var breakEnabled = true
    /// Continuous work before a break nudge.
    public var workMinutes = 50
    /// An idle gap (or sleep / lock) at least this long counts as a break.
    public var breakMinutes = 5
    /// Minimum spacing between two nudges of the same kind.
    public var renudgeMinutes = 10
    public var waterEnabled = true
    /// Present (active) time between two water nudges.
    public var waterIntervalMinutes = 60
    public var dailyGoal = 8

    public static let workRange = 10...180
    public static let breakRange = 1...30
    public static let renudgeRange = 1...60
    public static let waterRange = 15...240
    public static let goalRange = 1...20

    public init() {}

    public init(breakEnabled: Bool = true, workMinutes: Int = 50, breakMinutes: Int = 5, renudgeMinutes: Int = 10,
                waterEnabled: Bool = true, waterIntervalMinutes: Int = 60, dailyGoal: Int = 8) {
        self.breakEnabled = breakEnabled; self.workMinutes = workMinutes; self.breakMinutes = breakMinutes
        self.renudgeMinutes = renudgeMinutes; self.waterEnabled = waterEnabled
        self.waterIntervalMinutes = waterIntervalMinutes; self.dailyGoal = dailyGoal
    }

    public static func read(_ c: ConfigSection) -> BreakSettings {
        var s = BreakSettings()
        s.breakEnabled = c.bool("breakEnabled", default: true)
        s.workMinutes = c.integer("workMinutes", default: 50, in: workRange)
        s.breakMinutes = c.integer("breakMinutes", default: 5, in: breakRange)
        s.renudgeMinutes = c.integer("renudgeMinutes", default: 10, in: renudgeRange)
        s.waterEnabled = c.bool("waterEnabled", default: true)
        s.waterIntervalMinutes = c.integer("waterIntervalMinutes", default: 60, in: waterRange)
        s.dailyGoal = c.integer("dailyGoal", default: 8, in: goalRange)
        return s
    }

    /// The same ranges as the config file, for values built in code.
    public func clamped() -> BreakSettings {
        func clamp(_ v: Int, _ r: ClosedRange<Int>) -> Int { min(max(v, r.lowerBound), r.upperBound) }
        var s = self
        s.workMinutes = clamp(workMinutes, Self.workRange)
        s.breakMinutes = clamp(breakMinutes, Self.breakRange)
        s.renudgeMinutes = clamp(renudgeMinutes, Self.renudgeRange)
        s.waterIntervalMinutes = clamp(waterIntervalMinutes, Self.waterRange)
        s.dailyGoal = clamp(dailyGoal, Self.goalRange)
        return s
    }

    public var workSeconds: TimeInterval { TimeInterval(workMinutes) * 60 }
    public var breakSeconds: TimeInterval { TimeInterval(breakMinutes) * 60 }
    public var renudgeSeconds: TimeInterval { TimeInterval(renudgeMinutes) * 60 }
    public var waterSeconds: TimeInterval { TimeInterval(waterIntervalMinutes) * 60 }
}
