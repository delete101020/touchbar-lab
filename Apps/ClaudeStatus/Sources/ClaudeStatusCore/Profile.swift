import Foundation

/// A Claude Code profile = a config dir (`~/.claude`, `~/.claude-work`, ...).
/// Identified by its standardized absolute path.
public struct Profile: Hashable, Codable, Sendable, Comparable {
    public let configDir: String

    public init(configDir: String) {
        self.configDir = Profile.normalize(configDir)
    }

    public static func defaultConfigDir(home: String = NSHomeDirectory()) -> String {
        (home as NSString).appendingPathComponent(".claude")
    }

    /// Expands `~`, standardizes `.`/`..`, and drops any trailing slash.
    public static func normalize(_ path: String) -> String {
        var p = (path as NSString).expandingTildeInPath
        p = (p as NSString).standardizingPath
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// Short label: `.claude` -> "default", `.claude-work` -> "work",
    /// `.claude_x`/`.claudex` -> "x", anything else -> dir name without a leading dot.
    public var label: String {
        let name = (configDir as NSString).lastPathComponent
        if name == ".claude" || name == "claude" { return "default" }
        for prefix in [".claude-", ".claude_", ".claude.", "claude-"] where name.hasPrefix(prefix) {
            let rest = String(name.dropFirst(prefix.count))
            if !rest.isEmpty { return rest }
        }
        if name.hasPrefix(".") && name.count > 1 { return String(name.dropFirst()) }
        return name.isEmpty ? "default" : name
    }

    public var isDefault: Bool { label == "default" }

    /// Stable index into a colour palette of `paletteSize` entries (FNV-1a over the
    /// label, so the same profile always gets the same colour across launches).
    /// The default profile always gets index 0.
    public func colorIndex(paletteSize: Int) -> Int {
        guard paletteSize > 1 else { return 0 }
        if isDefault { return 0 }
        var hash: UInt32 = 2166136261
        for byte in label.utf8 { hash = (hash ^ UInt32(byte)) &* 16777619 }
        return 1 + Int(hash % UInt32(paletteSize - 1))
    }

    public static func < (a: Profile, b: Profile) -> Bool {
        if a.isDefault != b.isDefault { return a.isDefault }
        return a.label < b.label
    }
}

/// How the hook CLI determined the profile. Sent along for diagnostics.
public enum ProfileSource: String, Codable, Sendable {
    case env          // CLAUDE_CONFIG_DIR in the hook's environment
    case transcript   // derived from transcript_path (<configDir>/projects/<slug>/<id>.jsonl)
    case fallback     // neither available: assume ~/.claude
}

public enum ProfileDetector {
    /// `<configDir>/projects/<slug>/<session>.jsonl` -> `<configDir>`.
    public static func configDir(fromTranscriptPath path: String) -> String? {
        guard !path.isEmpty else { return nil }
        let p = Profile.normalize(path)
        guard let r = p.range(of: "/projects/", options: .backwards) else { return nil }
        let dir = String(p[p.startIndex..<r.lowerBound])
        return dir.isEmpty ? nil : dir
    }

    /// 1. CLAUDE_CONFIG_DIR from the hook's environment (hooks inherit Claude Code's env).
    /// 2. Unset -> derive from `transcript_path` (always under `<configDir>/projects/`).
    /// 3. Neither -> `~/.claude`.
    /// The app separately logs when (1) and (2) disagree.
    public static func detect(environment: [String: String],
                              transcriptPath: String?,
                              home: String = NSHomeDirectory()) -> (Profile, ProfileSource) {
        if let env = environment["CLAUDE_CONFIG_DIR"], !env.trimmingCharacters(in: .whitespaces).isEmpty {
            let expanded = env.hasPrefix("~") ? (home as NSString).appendingPathComponent(String(env.dropFirst(2))) : env
            return (Profile(configDir: expanded), .env)
        }
        if let t = transcriptPath, let dir = configDir(fromTranscriptPath: t) {
            return (Profile(configDir: dir), .transcript)
        }
        return (Profile(configDir: Profile.defaultConfigDir(home: home)), .fallback)
    }
}

/// Composite session identity: session IDs are only unique within a profile.
public struct SessionKey: Hashable, Codable, Sendable, CustomStringConvertible {
    public let profile: Profile
    public let sessionId: String

    public init(profile: Profile, sessionId: String) {
        self.profile = profile
        self.sessionId = sessionId
    }

    public var description: String { "\(profile.label)/\(sessionId.prefix(8))" }
}
