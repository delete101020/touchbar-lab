import ClaudeStatusCore
import ClipboardCore
import FocusCore
import Darwin
import Foundation

/// Owns the session store and the open permission connections. Main-actor only.
@MainActor
final class AppModel {
    private(set) var store = SessionStore()
    let debug: Bool
    /// Called after every state change (UI refresh).
    var onChange: (() -> Void)?
    /// Called when a new permission request is queued.
    var onPermissionQueued: ((PermissionRequest) -> Void)?
    /// --debug only: show (true) / hide (false) the expanded bar.
    var onDebugBar: ((Bool) -> Void)?
    /// --debug only: clipboard segment test hooks (show/hide/tap/longpress/clear/write).
    /// The handler owns `conn` (replies and closes it).
    var onDebugClip: ((WireMessage, Connection) -> Void)?
    /// Clipboard state for the `status` reply (kinds/lengths only).
    var clipboardSnapshot: (() -> ClipSnapshot?)?
    /// --debug only: focus-sounds test hooks. The handler owns `conn`.
    var onDebugFocus: ((WireMessage, Connection) -> Void)?
    /// Focus-sounds state for the `status` reply.
    var focusSnapshot: (() -> FocusSnapshot?)?
    /// A session finished its turn (Stop hook event).
    var onTurnFinished: (() -> Void)?

    private var permissionConnections: [String: Connection] = [:]
    private var tokenRefreshAt: [SessionKey: Date] = [:]
    private let tokenQueue = DispatchQueue(label: "claude-status.tokens", qos: .utility)

    init(debug: Bool) {
        self.debug = debug
    }

    // MARK: Socket input

    func handle(_ msg: WireMessage, from conn: Connection) {
        switch msg.kind {
        case .event:
            handleEvent(msg)
            conn.close()
        case .permission:
            handlePermission(msg, conn: conn)
        case .status:
            var snap = store.snapshot(debug: debug)
            snap.clipboard = clipboardSnapshot?()
            snap.focus = focusSnapshot?()
            conn.send(WireMessage(kind: .statusReply, snapshot: snap))
            conn.close()
        case .debugAnswer:
            handleDebugAnswer(msg)
            conn.close()
        case .debugBar:
            if debug {
                log("debug-bar \(msg.behavior ?? "?")")
                onDebugBar?(msg.behavior == "show")
            } else {
                log("debug-bar IGNORED: app not launched with --debug")
            }
            conn.close()
        case .debugClip:
            if debug, let handler = onDebugClip {
                log("debug-clip \(msg.behavior ?? "?")\(msg.id.map { " " + $0 } ?? "")")
                handler(msg, conn)
            } else {
                log("debug-clip IGNORED: app not launched with --debug")
                conn.close()
            }
        case .debugFocus:
            if debug, let handler = onDebugFocus {
                log("debug-focus \(msg.behavior ?? "?")\(msg.text.map { " " + $0 } ?? "")")
                handler(msg, conn)
            } else {
                log("debug-focus IGNORED: app not launched with --debug")
                conn.close()
            }
        case .decision, .statusReply:
            log("socket: ignoring unexpected '\(msg.kind.rawValue)' from client #\(conn.serial)")
            conn.close()
        }
    }

    func connectionClosed(_ conn: Connection) {
        guard let id = permissionConnections.first(where: { $0.value === conn })?.key else { return }
        permissionConnections[id] = nil
        if let req = store.resolvePermission(id: id) {
            log("permission \(id.prefix(8)) [\(req.key)] withdrawn: hook disconnected (timeout, answered in terminal, or Claude Code cancelled)")
            onChange?()
        }
    }

    private func profile(for msg: WireMessage, event: HookEvent) -> Profile {
        let profile = Profile(configDir: msg.configDir ?? Profile.defaultConfigDir())
        if let t = event.transcriptPath, let fromTranscript = ProfileDetector.configDir(fromTranscriptPath: t),
           Profile(configDir: fromTranscript) != profile {
            log("profile: WARNING hook reported \(profile.configDir) (via \(msg.configDirSource?.rawValue ?? "?")) but transcript_path is under \(fromTranscript)")
        }
        return profile
    }

    private func handleEvent(_ msg: WireMessage) {
        guard let json = msg.hook, let ev = HookEvent(json: json) else {
            log("event: ignoring message without hook_event_name/session_id")
            return
        }
        let profile = profile(for: msg, event: ev)
        let key = SessionKey(profile: profile, sessionId: ev.sessionId)
        let before = store.state(of: key)
        if ev.name == "PermissionRequest" {
            // A PermissionRequest sent as a plain event is informational only.
            log("event: PermissionRequest received as fire-and-forget event; not queueing")
        }
        store.apply(ev, profile: profile, pid: msg.pid)
        let after = store.state(of: key)
        let extra = [ev.toolName, ev.notificationType, ev.reason, ev.source].compactMap { $0 }.joined(separator: " ")
        log("event: \(ev.name)\(extra.isEmpty ? "" : " (\(extra))") session=\(key) project=\(ev.projectName) state: \(before?.rawValue ?? "-") -> \(after?.rawValue ?? "removed") [profile via \(msg.configDirSource?.rawValue ?? "?")]")
        if ["Stop", "PostToolUse", "UserPromptSubmit", "SessionStart", "Notification"].contains(ev.name) {
            refreshTokens(key)
        }
        if ev.name == "SessionEnd" { tokenRefreshAt[key] = nil }
        onChange?()
        if ev.name == "Stop" { onTurnFinished?() }
    }

    private func handlePermission(_ msg: WireMessage, conn: Connection) {
        guard let id = msg.id, !id.isEmpty, let json = msg.hook, let ev = HookEvent(json: json) else {
            log("permission: malformed request; closing (hook will fall back to the terminal prompt)")
            conn.close()
            return
        }
        let profile = profile(for: msg, event: ev)
        let req = store.enqueuePermission(id: id, event: ev, profile: profile, pid: msg.pid)
        permissionConnections[id] = conn
        log("permission \(id.prefix(8)) queued: [\(req.key)] \(req.project) \(req.toolName): \(req.summary) (queue=\(store.permissions.count))")
        onPermissionQueued?(req)
        onChange?()
    }

    private func handleDebugAnswer(_ msg: WireMessage) {
        guard debug else {
            log("debug-answer IGNORED: app not launched with --debug")
            return
        }
        guard let target = msg.id ?? store.permissions.first?.id else {
            log("debug-answer: no pending permission")
            return
        }
        switch msg.behavior {
        case "allow": answer(id: target, .allow, via: "debug-answer")
        case "deny": answer(id: target, .deny, via: "debug-answer")
        case "dismiss": dismiss(id: target, via: "debug-answer")
        default: log("debug-answer: unknown behavior \(msg.behavior ?? "nil")")
        }
    }

    // MARK: User actions

    /// Sends a decision to the waiting hook. The ONLY callers are the Touch Bar
    /// Allow/Deny buttons and (with --debug only) the debug-answer message.
    func answer(id: String, _ decision: PermissionDecision, via source: String) {
        guard let conn = permissionConnections.removeValue(forKey: id) else {
            log("answer \(decision.rawValue) for \(id.prefix(8)) ignored: request no longer pending")
            store.resolvePermission(id: id)
            onChange?()
            return
        }
        let sent = conn.send(WireMessage(kind: .decision, id: id, behavior: decision.rawValue))
        conn.close()
        let req = store.resolvePermission(id: id)
        log("permission \(id.prefix(8)) [\(req.map { "\($0.key)" } ?? "?")] answered \(decision.rawValue.uppercased()) via \(source) (delivered=\(sent))")
        onChange?()
    }

    /// Closes the hook connection without a decision -> Claude Code shows its own prompt.
    func dismiss(id: String, via source: String) {
        let conn = permissionConnections.removeValue(forKey: id)
        conn?.close()
        store.resolvePermission(id: id)
        log("permission \(id.prefix(8)) dismissed via \(source); falling back to the terminal prompt")
        onChange?()
    }

    func dismissAll() {
        for id in store.permissions.map(\.id) { dismiss(id: id, via: "quit") }
    }

    // MARK: Maintenance

    func prune() {
        let result = store.prune(isAlive: { pid in kill(pid, 0) == 0 || errno == EPERM })
        for id in result.permissions {
            permissionConnections.removeValue(forKey: id)?.close()
        }
        if !result.sessions.isEmpty {
            log("prune: removed \(result.sessions.map(\.description).joined(separator: ", "))")
            for k in result.sessions { tokenRefreshAt[k] = nil }
            onChange?()
        }
    }

    private func refreshTokens(_ key: SessionKey) {
        guard let path = store.sessions[key]?.transcriptPath, !path.isEmpty else { return }
        let now = Date()
        if let last = tokenRefreshAt[key], now.timeIntervalSince(last) < 3 { return }
        tokenRefreshAt[key] = now
        tokenQueue.async { [weak self] in
            let tokens = TranscriptTokens.contextTokens(transcriptPath: path)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.store.sessions[key] != nil, let tokens else { return }
                    if self.store.sessions[key]?.contextTokens != tokens {
                        self.store.setContextTokens(tokens, for: key)
                        self.onChange?()
                    }
                }
            }
        }
    }
}
