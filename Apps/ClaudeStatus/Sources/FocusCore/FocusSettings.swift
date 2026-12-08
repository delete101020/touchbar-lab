import BarConfig
import Foundation

/// `segments.focus` in the config file (`enabled` is read by the host).
public struct FocusSettings: Equatable, Sendable {
    public static let defaultHotKey = try! HotKeySpec.parse("ctrl+alt+cmd+N").get()

    /// nil = no global hot key.
    public var hotKey: HotKeySpec? = FocusSettings.defaultHotKey
    /// Level while a permission request is pending (× the user's level).
    public var duckRatio: Float = FocusTuning.duckRatio
    /// Depth of the "turn finished" cue (× the user's level).
    public var dipRatio: Float = FocusTuning.dipRatio
    /// Resume this long after the microphone stops being used.
    public var meetingResumeDelay: TimeInterval = FocusTuning.meetingResumeDelay
    /// Timer choices, in minutes, as offered on the bar and in the menu.
    public var timerPresets: [Int] = FocusTimer.choices

    public init() {}

    public static func read(_ c: ConfigSection) -> FocusSettings {
        var s = FocusSettings()
        s.hotKey = c.hotKey("hotkey", default: defaultHotKey)
        // Ratios are capped below 1: ducking and the cue only ever lower the sound.
        s.duckRatio = Float(c.number("duckRatio", default: 0.25, in: 0...0.9))
        s.dipRatio = Float(c.number("dipRatio", default: 0.3, in: 0...0.9))
        s.meetingResumeDelay = c.number("meetingResumeDelaySeconds", default: FocusTuning.meetingResumeDelay, in: 0...120)
        let presets = c.numbers("timerPresetsMinutes", default: FocusTimer.choices.map(Double.init), in: 1...600, count: 1...6)
        // Whole minutes, ascending, no duplicates (they label the bar's segmented control).
        s.timerPresets = Array(Set(presets.map { Int($0.rounded()) })).sorted()
        return s
    }
}
