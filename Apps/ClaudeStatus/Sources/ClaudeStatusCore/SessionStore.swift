import Foundation

public enum SessionState: String, Codable, Sendable, CaseIterable {
    case ready            // started, nothing submitted yet
    case working          // processing a prompt / running tools
    case waiting          // waiting for user input (idle prompt, elicitation, ...)
    case permission       // a permission prompt is pending
    case done             // finished responding (Stop)

    public var label: String {
        switch self {
        case .ready: return "ready"
        case .working: return "working"
        case .waiting: return "waiting"
        case .permission: return "permission"
        case .done: return "done"
        }
    }
}

public enum AggregateState: String, Codable, Sendable {
    case none        // no sessions
    case idle        // sessions exist, none working / needing attention
    case working
    case attention   // some session waits for input or permission
}

public struct Session: Equatable, Sendable {
    public var key: SessionKey
    public var cwd: String?
    public var project: String
    /// State derived from lifecycle events (pending permissions override it, see `state`).
    public var baseState: SessionState
    public var lastEventAt: Date
    public var startedAt: Date
    public var pid: Int32?
    public var transcriptPath: String?
    public var contextTokens: Int?
    public var lastTool: String?
}

public struct PermissionRequest: Equatable, Sendable {
    public var id: String
    public var key: SessionKey
    public var project: String
    public var toolName: String
    public var summary: String
    public var createdAt: Date
}

/// Pure session/permission state machine. Not thread-safe; owned by the app's main actor.
public struct SessionStore: Sendable {
    public private(set) var sessions: [SessionKey: Session] = [:]
    /// FIFO; the first element is the one shown on the bar.
    public private(set) var permissions: [PermissionRequest] = []

    /// Sessions in done/ready/waiting state with no events for this long are pruned.
    public var idleExpiry: TimeInterval = 3 * 3600
    /// Any session with no events for this long is pruned (covers lost SessionEnd + no pid).
    public var hardExpiry: TimeInterval = 12 * 3600

    public init() {}

    public func state(of key: SessionKey) -> SessionState? {
        guard let s = sessions[key] else { return nil }
        if permissions.contains(where: { $0.key == key }) { return .permission }
        return s.baseState
    }

    /// Applies a lifecycle hook event. Returns the affected key (nil if ignored).
    @discardableResult
    public mutating func apply(_ ev: HookEvent, profile: Profile, pid: Int32?, now: Date = Date()) -> SessionKey? {
        let key = SessionKey(profile: profile, sessionId: ev.sessionId)

        if ev.name == "SessionEnd" {
            sessions[key] = nil
            permissions.removeAll { $0.key == key }
            return key
        }

        var s = sessions[key] ?? Session(key: key, cwd: ev.cwd, project: ev.projectName, baseState: .ready,
                                         lastEventAt: now, startedAt: now, pid: pid,
                                         transcriptPath: ev.transcriptPath, contextTokens: nil, lastTool: nil)
        if let cwd = ev.cwd, !cwd.isEmpty, ev.agentId == nil { s.cwd = cwd; s.project = ev.projectName }
        if let t = ev.transcriptPath, !t.isEmpty, ev.agentId == nil { s.transcriptPath = t }
        if let pid { s.pid = pid }
        s.lastEventAt = now

        switch ev.name {
        case "SessionStart":
            s.baseState = .ready
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "PostToolBatch",
             "SubagentStart", "SubagentStop", "PreCompact", "PostCompact", "PermissionDenied":
            s.baseState = .working
            if let tool = ev.toolName { s.lastTool = tool }
        case "PermissionRequest":
            // The queue entry (if the app accepted it) drives `.permission`.
            s.baseState = .working
            if let tool = ev.toolName { s.lastTool = tool }
        case "Notification":
            switch ev.notificationType ?? "" {
            case "idle_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input":
                s.baseState = .waiting
            case "permission_prompt":
                // Prompt visible in the terminal for ~6 s without a hook-driven request
                // (or ours timed out / was dismissed): the session needs the user.
                s.baseState = .waiting
            default:
                break
            }
        case "Stop", "StopFailure":
            s.baseState = .done
        default:
            break
        }
        sessions[key] = s
        return key
    }

    /// Adds a pending permission request (from a blocking PermissionRequest hook).
    public mutating func enqueuePermission(id: String, event ev: HookEvent, profile: Profile,
                                           pid: Int32?, now: Date = Date()) -> PermissionRequest {
        apply(ev, profile: profile, pid: pid, now: now)
        let key = SessionKey(profile: profile, sessionId: ev.sessionId)
        let tool = ev.toolName ?? "?"
        let req = PermissionRequest(id: id, key: key, project: sessions[key]?.project ?? ev.projectName,
                                    toolName: tool,
                                    summary: ToolSummary.summarize(toolName: tool, input: ev.toolInput),
                                    createdAt: now)
        permissions.removeAll { $0.id == id }
        permissions.append(req)
        return req
    }

    /// Removes a pending request (answered, dismissed, or the hook went away).
    @discardableResult
    public mutating func resolvePermission(id: String, now: Date = Date()) -> PermissionRequest? {
        guard let idx = permissions.firstIndex(where: { $0.id == id }) else { return nil }
        let req = permissions.remove(at: idx)
        if var s = sessions[req.key] {
            s.baseState = .working
            s.lastEventAt = now
            sessions[req.key] = s
        }
        return req
    }

    public mutating func setContextTokens(_ tokens: Int?, for key: SessionKey) {
        sessions[key]?.contextTokens = tokens
    }

    /// Removes sessions whose Claude process died or which went silent for too long.
    /// Returns removed keys and the ids of permission requests dropped with them.
    public mutating func prune(now: Date = Date(), isAlive: (Int32) -> Bool) -> (sessions: [SessionKey], permissions: [String]) {
        var removed: [SessionKey] = []
        for (key, s) in sessions {
            let age = now.timeIntervalSince(s.lastEventAt)
            let dead = s.pid.map { !isAlive($0) } ?? false
            let idleish = s.baseState != .working && !permissions.contains(where: { $0.key == key })
            if dead || age > hardExpiry || (idleish && age > idleExpiry) {
                removed.append(key)
            }
        }
        var droppedPerms: [String] = []
        for key in removed {
            sessions[key] = nil
            droppedPerms += permissions.filter { $0.key == key }.map(\.id)
            permissions.removeAll { $0.key == key }
        }
        return (removed, droppedPerms)
    }

    /// Sessions in display order: needing attention first, then working, then the rest;
    /// within a group by profile then project.
    public var orderedSessions: [Session] {
        func rank(_ st: SessionState) -> Int {
            switch st {
            case .permission: return 0
            case .waiting: return 1
            case .working: return 2
            case .done: return 3
            case .ready: return 4
            }
        }
        return sessions.values.sorted { a, b in
            let ra = rank(state(of: a.key) ?? .ready), rb = rank(state(of: b.key) ?? .ready)
            if ra != rb { return ra < rb }
            if a.key.profile != b.key.profile { return a.key.profile < b.key.profile }
            if a.project != b.project { return a.project < b.project }
            return a.startedAt < b.startedAt
        }
    }

    public var aggregate: AggregateState {
        if sessions.isEmpty && permissions.isEmpty { return .none }
        let states = sessions.keys.compactMap { state(of: $0) }
        if !permissions.isEmpty || states.contains(.permission) || states.contains(.waiting) { return .attention }
        if states.contains(.working) { return .working }
        return .idle
    }

    public func count(_ st: SessionState) -> Int {
        sessions.keys.filter { state(of: $0) == st }.count
    }

    public func snapshot(debug: Bool) -> StatusSnapshot {
        StatusSnapshot(
            aggregate: aggregate,
            sessions: orderedSessions.map {
                .init(profile: $0.key.profile.label, configDir: $0.key.profile.configDir,
                      sessionId: $0.key.sessionId, project: $0.project,
                      state: state(of: $0.key) ?? $0.baseState, contextTokens: $0.contextTokens)
            },
            permissions: permissions.map {
                .init(id: $0.id, profile: $0.key.profile.label, sessionId: $0.key.sessionId,
                      toolName: $0.toolName, summary: $0.summary)
            },
            debug: debug,
            clipboard: nil,
            focus: nil)
    }
}
