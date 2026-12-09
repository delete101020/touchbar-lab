import BarConfig
import Foundation

/// `segments.notes` in the config file (`enabled` is read by the host).
public struct NotesSettings: Equatable, Sendable {
    public static let defaultHotKey = try! HotKeySpec.parse("ctrl+alt+cmd+J").get()
    public static let defaultDirectory = "~/Documents/TouchBarNotes"

    /// nil = no global hot key.
    public var hotKey: HotKeySpec? = NotesSettings.defaultHotKey
    /// Absolute path (tilde already expanded).
    public var directory: String
    /// Notes of today shown on the bar.
    public var recentCount = 8

    public init(home: String = NSHomeDirectory()) {
        directory = Self.expandTilde(Self.defaultDirectory, home: home)
    }

    public static func read(_ c: ConfigSection, home: String = NSHomeDirectory()) -> NotesSettings {
        var s = NotesSettings(home: home)
        s.hotKey = c.hotKey("hotkey", default: defaultHotKey)
        var dir = c.string("directory", default: defaultDirectory).trimmingCharacters(in: .whitespaces)
        if dir.isEmpty {
            c.issue("directory", "empty; using \(defaultDirectory)")
            dir = defaultDirectory
        }
        let expanded = expandTilde(dir, home: home)
        if expanded.hasPrefix("/") {
            s.directory = (expanded as NSString).standardizingPath
        } else {
            c.issue("directory", "\"\(dir)\" is not an absolute path or ~/…; using \(defaultDirectory)")
            s.directory = expandTilde(defaultDirectory, home: home)
        }
        s.recentCount = c.integer("recentCount", default: 8, in: 1...30)
        return s
    }

    /// `~` and `~/…` become `home` and `home/…`. `~user` is not supported (left as is).
    public static func expandTilde(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return (home as NSString).appendingPathComponent(String(path.dropFirst(2))) }
        return path
    }
}

/// `segments.today` in the config file (`enabled` is read by the host).
public struct TodaySettings: Equatable, Sendable {
    /// Tasks the list holds before "+" is hidden.
    public var maxTasks = 3
    /// On a new day, undone tasks are kept (done ones are always dropped).
    public var carryOver = true
    /// nil = no global hot key (the default).
    public var hotKey: HotKeySpec?

    public init() {}

    public static func read(_ c: ConfigSection) -> TodaySettings {
        var s = TodaySettings()
        s.maxTasks = c.integer("maxTasks", default: 3, in: 1...6)
        s.carryOver = c.bool("carryOver", default: true)
        s.hotKey = c.hotKey("hotkey", default: nil)
        return s
    }
}
