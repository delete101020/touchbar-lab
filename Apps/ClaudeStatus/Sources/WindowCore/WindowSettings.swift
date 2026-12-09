import BarConfig
import Foundation

/// `segments.windows` in the config file (`enabled` is read by the host).
public struct WindowSettings: Equatable, Sendable {
    /// Points between windows and screen edges, and between two tiles.
    public var gapPoints: Int = 0
    /// Opens / closes the windows mode. nil (the default) = no global hot key.
    public var hotKey: HotKeySpec? = nil

    public init() {}

    public static func read(_ c: ConfigSection) -> WindowSettings {
        var s = WindowSettings()
        s.gapPoints = c.integer("gapPoints", default: 0, in: 0...32)
        s.hotKey = c.hotKey("hotkey", default: nil)
        return s
    }
}
