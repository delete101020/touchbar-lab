import Foundation

/// Typed view over the hook input JSON (fields per https://code.claude.com/docs/en/hooks).
public struct HookEvent: Equatable, Sendable {
    public var name: String               // hook_event_name
    public var sessionId: String          // session_id
    public var cwd: String?
    public var transcriptPath: String?
    public var toolName: String?
    public var toolInput: JSONValue?
    public var notificationType: String?  // Notification: notification_type
    public var message: String?           // Notification: message
    public var reason: String?            // SessionEnd: reason
    public var source: String?            // SessionStart: source
    public var agentId: String?           // set when the hook fires inside a subagent

    public init?(json: JSONValue) {
        guard let name = json["hook_event_name"]?.stringValue,
              let sid = json["session_id"]?.stringValue, !sid.isEmpty else { return nil }
        self.name = name
        self.sessionId = sid
        cwd = json["cwd"]?.stringValue
        transcriptPath = json["transcript_path"]?.stringValue
        toolName = json["tool_name"]?.stringValue
        toolInput = json["tool_input"]
        notificationType = json["notification_type"]?.stringValue
        message = json["message"]?.stringValue
        reason = json["reason"]?.stringValue
        source = json["source"]?.stringValue
        agentId = json["agent_id"]?.stringValue
    }

    public var projectName: String {
        guard let cwd, !cwd.isEmpty else { return "?" }
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? cwd : name
    }
}

/// Builds a short one-line description of what a tool call wants to do.
public enum ToolSummary {
    public static func summarize(toolName: String, input: JSONValue?, maxLength: Int = 90) -> String {
        let s: String
        func str(_ k: String) -> String? { input?[k]?.stringValue }
        func shortPath(_ p: String) -> String {
            let comps = p.split(separator: "/")
            return comps.suffix(2).joined(separator: "/")
        }
        switch toolName {
        case "Bash", "Monitor":
            s = str("command") ?? ""
        case "Edit", "MultiEdit", "Write", "Read", "NotebookEdit":
            s = str("file_path").map(shortPath) ?? str("notebook_path").map(shortPath) ?? ""
        case "WebFetch":
            s = str("url") ?? ""
        case "WebSearch":
            s = str("query") ?? ""
        case "Glob", "Grep":
            s = str("pattern") ?? ""
        case "Task", "Agent":
            s = str("description") ?? str("prompt") ?? ""
        default:
            if toolName.hasPrefix("mcp__") {
                let parts = toolName.split(separator: "_", omittingEmptySubsequences: true)
                let first = firstString(input) ?? ""
                s = parts.count >= 2 ? "\(parts.dropFirst().joined(separator: "_")) \(first)" : first
            } else {
                s = firstString(input) ?? ""
            }
        }
        return truncate(collapseWhitespace(s), to: maxLength)
    }

    static func firstString(_ v: JSONValue?) -> String? {
        guard let o = v?.objectValue else { return nil }
        for k in o.keys.sorted() { if let s = o[k]?.stringValue, !s.isEmpty { return s } }
        return nil
    }

    public static func collapseWhitespace(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public static func truncate(_ s: String, to n: Int) -> String {
        guard s.count > n, n > 1 else { return s }
        return String(s.prefix(n - 1)) + "…"
    }
}
