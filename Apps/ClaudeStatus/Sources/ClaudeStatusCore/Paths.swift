import Foundation

public enum Paths {
    /// Per-user runtime dir (created 0700 by the app).
    public static var supportDir: String {
        if let override = ProcessInfo.processInfo.environment["CLAUDE_STATUS_DIR"], !override.isEmpty {
            return Profile.normalize(override)
        }
        return (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/ClaudeStatus")
    }

    /// Unix domain socket path. Overridable with CLAUDE_STATUS_SOCKET (tests).
    /// Note: sun_path is limited to 104 bytes on macOS.
    public static var socketPath: String {
        if let override = ProcessInfo.processInfo.environment["CLAUDE_STATUS_SOCKET"], !override.isEmpty {
            return override
        }
        return (supportDir as NSString).appendingPathComponent("claude-status.sock")
    }

    public static var logPath: String {
        (supportDir as NSString).appendingPathComponent("claude-status.log")
    }

    /// The user's config file. `--debug` runs use their own file, so tests never read
    /// (or create) the real one.
    public static func configPath(debug: Bool) -> String {
        (supportDir as NSString).appendingPathComponent(debug ? "config-debug.json" : "config.json")
    }

    /// Where scripts/login-agent installs its LaunchAgent (read here only to report it).
    public static let launchAgentLabel = "dev.touchbarlab.ClaudeStatus"
    public static var launchAgentPath: String {
        (NSHomeDirectory() as NSString).appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }
}
