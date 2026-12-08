import BarConfig
import Foundation

/// `segments.clipboard` in the config file (`enabled` is read by the host).
public struct ClipboardSettings: Equatable, Sendable {
    public static let defaultHotKey = try! HotKeySpec.parse("ctrl+alt+cmd+V").get()

    /// nil = no global hot key.
    public var hotKey: HotKeySpec? = ClipboardSettings.defaultHotKey
    /// Recent (unpinned) entries kept in memory.
    public var historySize = 25
    /// How often the pasteboard's change count is checked.
    public var pollInterval: TimeInterval = 0.5

    public init() {}

    public static func read(_ c: ConfigSection) -> ClipboardSettings {
        var s = ClipboardSettings()
        s.hotKey = c.hotKey("hotkey", default: defaultHotKey)
        s.historySize = c.integer("historySize", default: 25, in: 1...200)
        s.pollInterval = c.number("pollIntervalSeconds", default: 0.5, in: 0.1...5)
        return s
    }
}
