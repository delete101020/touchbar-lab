import Foundation
import Testing
@testable import ClaudeStatusCore

private let home = Profile(configDir: "/Users/u/.claude")
private let work = Profile(configDir: "/Users/u/.claude-work")

private func event(_ name: String, session: String = "s1", cwd: String = "/Users/u/Projects/alpha",
                   extra: [String: JSONValue] = [:]) -> HookEvent {
    var o: [String: JSONValue] = [
        "hook_event_name": .string(name),
        "session_id": .string(session),
        "cwd": .string(cwd),
        "transcript_path": .string("/Users/u/.claude/projects/x/\(session).jsonl"),
    ]
    for (k, v) in extra { o[k] = v }
    return HookEvent(json: .object(o))!
}

@Suite struct SessionStoreTests {
    @Test func lifecycle() {
        var store = SessionStore()
        let t0 = Date(timeIntervalSince1970: 1000)
        let key = SessionKey(profile: home, sessionId: "s1")

        store.apply(event("SessionStart", extra: ["source": .string("startup")]), profile: home, pid: 42, now: t0)
        #expect(store.state(of: key) == .ready)
        #expect(store.sessions[key]?.project == "alpha")
        #expect(store.aggregate == .idle)

        store.apply(event("UserPromptSubmit"), profile: home, pid: 42, now: t0)
        #expect(store.state(of: key) == .working)
        #expect(store.aggregate == .working)

        store.apply(event("PreToolUse", extra: ["tool_name": .string("Bash")]), profile: home, pid: 42, now: t0)
        #expect(store.sessions[key]?.lastTool == "Bash")

        let req = store.enqueuePermission(
            id: "p1",
            event: event("PermissionRequest", extra: ["tool_name": .string("Bash"),
                                                     "tool_input": .object(["command": .string("rm -rf   node_modules\n")])]),
            profile: home, pid: 42, now: t0)
        #expect(req.summary == "rm -rf node_modules")
        #expect(store.state(of: key) == .permission)
        #expect(store.aggregate == .attention)

        // Other events don't clear a pending permission.
        store.apply(event("PostToolUse"), profile: home, pid: 42, now: t0)
        #expect(store.state(of: key) == .permission)

        #expect(store.resolvePermission(id: "p1")?.id == "p1")
        #expect(store.state(of: key) == .working)
        #expect(store.resolvePermission(id: "p1") == nil)

        store.apply(event("Notification", extra: ["notification_type": .string("idle_prompt")]), profile: home, pid: 42, now: t0)
        #expect(store.state(of: key) == .waiting)

        store.apply(event("Stop"), profile: home, pid: 42, now: t0)
        #expect(store.state(of: key) == .done)

        store.apply(event("SessionEnd", extra: ["reason": .string("prompt_input_exit")]), profile: home, pid: 42, now: t0)
        #expect(store.state(of: key) == nil)
        #expect(store.aggregate == .none)
    }

    @Test func sessionEndDropsPendingPermissions() {
        var store = SessionStore()
        _ = store.enqueuePermission(id: "p1", event: event("PermissionRequest", extra: ["tool_name": .string("Write")]),
                                    profile: home, pid: nil)
        store.apply(event("SessionEnd"), profile: home, pid: nil)
        #expect(store.permissions.isEmpty)
    }

    @Test func permissionQueueIsFIFO() {
        var store = SessionStore()
        _ = store.enqueuePermission(id: "a", event: event("PermissionRequest", session: "s1"), profile: home, pid: nil)
        _ = store.enqueuePermission(id: "b", event: event("PermissionRequest", session: "s2"), profile: work, pid: nil)
        _ = store.enqueuePermission(id: "c", event: event("PermissionRequest", session: "s1"), profile: home, pid: nil)
        #expect(store.permissions.map(\.id) == ["a", "b", "c"])
        store.resolvePermission(id: "a")
        #expect(store.permissions.first?.id == "b")
        #expect(store.permissions.first?.key.profile == work)
        // s1 still has "c" pending.
        #expect(store.state(of: SessionKey(profile: home, sessionId: "s1")) == .permission)
    }

    @Test func pruneDeadPidAndStale() {
        var store = SessionStore()
        let t0 = Date(timeIntervalSince1970: 0)
        store.apply(event("SessionStart", session: "alive"), profile: home, pid: 1, now: t0)
        store.apply(event("SessionStart", session: "dead"), profile: home, pid: 999_999, now: t0)
        _ = store.enqueuePermission(id: "pd", event: event("PermissionRequest", session: "dead"), profile: home, pid: 999_999, now: t0)
        store.apply(event("SessionStart", session: "nopid-old"), profile: home, pid: nil, now: t0)
        store.apply(event("UserPromptSubmit", session: "nopid-working"), profile: home, pid: nil, now: t0)

        let now = t0.addingTimeInterval(4 * 3600)  // > idleExpiry (3h), < hardExpiry (12h)
        let r = store.prune(now: now, isAlive: { $0 == 1 })
        let removed = Set(r.sessions.map(\.sessionId))
        #expect(removed.contains("dead"))
        #expect(removed.contains("nopid-old"))
        #expect(removed.contains("alive"))         // idle for 4h, also expired
        #expect(!removed.contains("nopid-working")) // working: only hard expiry applies
        #expect(r.permissions == ["pd"])

        let r2 = store.prune(now: t0.addingTimeInterval(13 * 3600), isAlive: { _ in true })
        #expect(r2.sessions.map(\.sessionId) == ["nopid-working"])
    }

    @Test func orderingPutsAttentionFirst() {
        var store = SessionStore()
        store.apply(event("Stop", session: "a", cwd: "/p/aaa"), profile: home, pid: nil)
        store.apply(event("UserPromptSubmit", session: "b", cwd: "/p/bbb"), profile: home, pid: nil)
        _ = store.enqueuePermission(id: "x", event: event("PermissionRequest", session: "c", cwd: "/p/ccc"), profile: work, pid: nil)
        #expect(store.orderedSessions.map(\.project) == ["ccc", "bbb", "aaa"])
    }

    @Test func ignoresMalformedEvents() {
        #expect(HookEvent(json: .object(["hook_event_name": .string("Stop")])) == nil)
        #expect(HookEvent(json: .object(["session_id": .string("x")])) == nil)
        #expect(HookEvent(json: .string("nope")) == nil)
    }

    @Test func subagentEventsDontOverrideCwd() {
        var store = SessionStore()
        store.apply(event("SessionStart", cwd: "/p/main"), profile: home, pid: nil)
        store.apply(event("PreToolUse", cwd: "/p/elsewhere", extra: ["agent_id": .string("agent-1")]), profile: home, pid: nil)
        #expect(store.sessions[SessionKey(profile: home, sessionId: "s1")]?.project == "main")
    }
}
