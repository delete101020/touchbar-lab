import BarConfig
import Foundation

/// The app's own part of the config file (the segments read theirs through the host).
///
/// What config can NOT do, by construction: there is no key for debug commands, for
/// answering permission requests automatically, or for pasting without Accessibility.
/// Unknown keys are ignored (and logged), so writing such a key has no effect.
public struct AppSettings: Equatable, Sendable {
    /// Allow/Deny ignore taps for this long after a permission request appears. Config may
    /// raise it but never lower it below this floor.
    public static let armDelayFloor: TimeInterval = 0.4
    public static let armDelayMax: TimeInterval = 5

    public var armDelay: TimeInterval = AppSettings.armDelayFloor
    /// A session idle (or waiting) this long is dropped.
    public var idleExpiry: TimeInterval = 3 * 3600
    /// Any session is dropped after this long without an event.
    public var hardExpiry: TimeInterval = 12 * 3600
    /// How often sessions are checked for expiry / dead processes.
    public var pruneInterval: TimeInterval = 15

    public init() {}

    /// Reads `version`, `permission` and `sessions` from the root of the document.
    public static func read(_ root: ConfigSection) -> AppSettings {
        var s = AppSettings()
        _ = root.integer("version", default: 1, in: 1...1)
        let p = root.section("permission")
        s.armDelay = p.number("armDelaySeconds", default: armDelayFloor, in: armDelayFloor...armDelayMax)
        let sess = root.section("sessions")
        let idleMin = sess.number("idleExpiryMinutes", default: 180, in: 5...(7 * 24 * 60))
        var hardMin = sess.number("hardExpiryMinutes", default: 720, in: 5...(7 * 24 * 60))
        if hardMin < idleMin {
            sess.issue("hardExpiryMinutes", "\(Int(hardMin)) is below idleExpiryMinutes (\(Int(idleMin))); using \(Int(idleMin))")
            hardMin = idleMin
        }
        s.idleExpiry = idleMin * 60
        s.hardExpiry = hardMin * 60
        s.pruneInterval = sess.number("pruneIntervalSeconds", default: 15, in: 5...300)
        return s
    }

    /// The arm delay actually used: whatever the caller passes, never below the floor.
    public static func effectiveArmDelay(_ requested: TimeInterval) -> TimeInterval {
        guard requested.isFinite else { return armDelayFloor }
        return min(armDelayMax, max(armDelayFloor, requested))
    }
}
