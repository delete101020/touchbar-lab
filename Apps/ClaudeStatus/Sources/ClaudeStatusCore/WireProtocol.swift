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
/// any -> app:   `debug-segment` a test command for one bar segment, --debug only:
///               segment = segment id ("clipboard", "focus", …), behavior = command name,
///               id = target (a slot, …), text = free-form argument, args = named arguments.
///               "show" / "hide" open / close the segment's mode; every other command is
///               the segment's own (see docs/adding-a-segment.md and each segment's doc).
///               Replies with one `status-reply` (id "ok" | "error"), then closes.
public struct WireMessage: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case event
        case permission
        case decision
        case status
        case statusReply = "status-reply"
        case debugAnswer = "debug-answer"
        case debugBar = "debug-bar"      // behavior "show" | "hide"; --debug only
        case debugSegment = "debug-segment"  // see above; --debug only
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
    /// debug-segment: target segment id.
    public var segment: String?
    /// debug-segment: free-form argument.
    public var text: String?
    /// debug-segment: named arguments.
    public var args: [String: String]?

    public init(kind: Kind, id: String? = nil, hook: JSONValue? = nil, configDir: String? = nil,
                configDirSource: ProfileSource? = nil, envConfigDir: String? = nil, pid: Int32? = nil,
                behavior: String? = nil, snapshot: StatusSnapshot? = nil,
                segment: String? = nil, text: String? = nil, args: [String: String]? = nil) {
        self.kind = kind
        self.id = id
        self.hook = hook
        self.configDir = configDir
        self.configDirSource = configDirSource
        self.envConfigDir = envConfigDir
        self.pid = pid
        self.behavior = behavior
        self.snapshot = snapshot
        self.segment = segment
        self.text = text
        self.args = args
    }

    enum CodingKeys: String, CodingKey {
        case kind, id, hook, pid, behavior, snapshot, segment, text, args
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
    /// Each bar segment's slice ("clipboard", "focus", …), keyed by segment id. Encoded as
    /// top-level keys next to the fields above (so a slice reads `snapshot.clipboard`).
    public var segments: [String: JSONValue]
    /// Setup checks (hooks, Accessibility, signing, login item, config); read-only.
    public var setup: SetupReport?

    /// Keys of the fields above: segment ids may not use them.
    public static let reservedKeys: Set<String> = ["aggregate", "sessions", "permissions", "debug", "setup"]

    public init(aggregate: AggregateState, sessions: [SessionInfo], permissions: [PermissionInfo], debug: Bool,
                segments: [String: JSONValue] = [:]) {
        self.aggregate = aggregate
        self.sessions = sessions
        self.permissions = permissions
        self.debug = debug
        self.segments = segments
    }

    /// Stores an encodable slice for `id` (nil when it cannot be encoded).
    public mutating func setSegment(_ id: String, _ value: any Encodable) {
        guard !Self.reservedKeys.contains(id),
              let data = try? JSONEncoder().encode(value),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        segments[id] = json
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        aggregate = try c.decode(AggregateState.self, forKey: Key("aggregate"))
        sessions = try c.decode([SessionInfo].self, forKey: Key("sessions"))
        permissions = try c.decode([PermissionInfo].self, forKey: Key("permissions"))
        debug = try c.decode(Bool.self, forKey: Key("debug"))
        setup = try c.decodeIfPresent(SetupReport.self, forKey: Key("setup"))
        var segs: [String: JSONValue] = [:]
        for k in c.allKeys where !Self.reservedKeys.contains(k.stringValue) {
            segs[k.stringValue] = try c.decode(JSONValue.self, forKey: k)
        }
        segments = segs
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(aggregate, forKey: Key("aggregate"))
        try c.encode(sessions, forKey: Key("sessions"))
        try c.encode(permissions, forKey: Key("permissions"))
        try c.encode(debug, forKey: Key("debug"))
        try c.encodeIfPresent(setup, forKey: Key("setup"))
        for (k, v) in segments where !Self.reservedKeys.contains(k) {
            try c.encode(v, forKey: Key(k))
        }
    }
}
