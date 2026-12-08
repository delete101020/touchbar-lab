import ClipboardCore
import FocusCore
import Foundation

/// Newline-delimited JSON messages exchanged over the app's Unix domain socket.
///
/// hook -> app:  `event`       fire-and-forget; hook closes right after writing.
/// hook -> app:  `permission`  hook keeps the connection open and waits for one
///                             `decision` line. EOF / anything else => no decision.
/// app -> hook:  `decision`    behavior "allow" | "deny" for the given id.
/// any -> app:   `status`      app replies with one `status-reply` line (read-only).
/// any -> app:   `debug-answer` honoured ONLY when the app was launched with --debug.
/// any -> app:   `debug-bar` (show/hide the expanded bar) likewise --debug only.
/// any -> app:   `debug-clip` clipboard segment test hooks, --debug only:
///               behavior "show" | "hide" | "tap" | "longpress" (id = slot "r0"/"p0") |
///               "detail" (id = slot: open its transform row) | "transform" (id = slot,
///               text = transform id) |
///               "clear" | "write" (text/types/imageSize; only into a private debug pasteboard).
/// any -> app:   `debug-focus` focus-sounds test hooks, --debug only:
///               behavior "show" | "hide" | "play" | "stop" (play needs --debug-silent) |
///               "sound" (text = white|pink|brown) | "volume" (text = 0...1) |
///               "timer" (text = minutes, may be fractional, or "off") |
///               "mic" (text = on|off|real: simulate a meeting / back to Core Audio).
public struct WireMessage: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case event
        case permission
        case decision
        case status
        case statusReply = "status-reply"
        case debugAnswer = "debug-answer"
        case debugBar = "debug-bar"      // behavior "show" | "hide"; --debug only
        case debugClip = "debug-clip"    // see above; --debug only
        case debugFocus = "debug-focus"  // see above; --debug only
    }

    public var kind: Kind
    /// Permission request id (permission / decision / debug-answer).
    public var id: String?
    /// The raw hook input JSON (event / permission).
    public var hook: JSONValue?
    /// Profile config dir detected by the hook CLI.
    public var configDir: String?
    public var configDirSource: ProfileSource?
    /// CLAUDE_CONFIG_DIR as seen by the hook (nil if unset), for diagnostics.
    public var envConfigDir: String?
    /// PID of the Claude Code process that ran the hook (best effort), for pruning.
    public var pid: Int32?
    /// "allow" | "deny" (decision), or "allow" | "deny" | "dismiss" (debug-answer).
    public var behavior: String?
    /// status-reply payload.
    public var snapshot: StatusSnapshot?
    /// debug-clip "write": fake content for the private debug pasteboard.
    public var text: String?
    public var types: [String]?
    public var imageSize: Int?

    public init(kind: Kind, id: String? = nil, hook: JSONValue? = nil, configDir: String? = nil,
                configDirSource: ProfileSource? = nil, envConfigDir: String? = nil, pid: Int32? = nil,
                behavior: String? = nil, snapshot: StatusSnapshot? = nil,
                text: String? = nil, types: [String]? = nil, imageSize: Int? = nil) {
        self.kind = kind
        self.id = id
        self.hook = hook
        self.configDir = configDir
        self.configDirSource = configDirSource
        self.envConfigDir = envConfigDir
        self.pid = pid
        self.behavior = behavior
        self.snapshot = snapshot
        self.text = text
        self.types = types
        self.imageSize = imageSize
    }

    enum CodingKeys: String, CodingKey {
        case kind, id, hook, pid, behavior, snapshot, text, types
        case imageSize = "image_size"
        case configDir = "config_dir"
        case configDirSource = "config_dir_source"
        case envConfigDir = "env_config_dir"
    }

    /// One line of JSON terminated by "\n".
    public func encodedLine() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var d = try enc.encode(self)
        d.append(0x0A)
        return d
    }

    public static func decode(line: Data) throws -> WireMessage {
        try JSONDecoder().decode(WireMessage.self, from: line)
    }
}

/// Read-only view of the app state, returned for `status`.
public struct StatusSnapshot: Codable, Equatable, Sendable {
    public struct SessionInfo: Codable, Equatable, Sendable {
        public var profile: String
        public var configDir: String
        public var sessionId: String
        public var project: String
        public var state: SessionState
        public var contextTokens: Int?
    }
    public struct PermissionInfo: Codable, Equatable, Sendable {
        public var id: String
        public var profile: String
        public var sessionId: String
        public var toolName: String
        public var summary: String
    }
    public var aggregate: AggregateState
    public var sessions: [SessionInfo]
    public var permissions: [PermissionInfo]
    public var debug: Bool
    /// Clipboard segment state (kinds/lengths only; see ClipSnapshot).
    public var clipboard: ClipSnapshot?
    /// Focus-sounds segment state.
    public var focus: FocusSnapshot?
}
