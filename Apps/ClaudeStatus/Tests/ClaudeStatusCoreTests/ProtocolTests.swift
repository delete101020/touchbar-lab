import Foundation
import Testing
@testable import ClaudeStatusCore

@Suite struct ProtocolTests {
    @Test func debugSegmentRoundTrip() throws {
        let msg = WireMessage(kind: .debugSegment, id: "r0", behavior: "write", segment: "clipboard",
                              text: "x", args: ["types": "public.png", "image_size": "200"])
        let line = try msg.encodedLine()
        let s = String(decoding: line, as: UTF8.self)
        #expect(s.contains(#""kind":"debug-segment""#))
        #expect(s.contains(#""segment":"clipboard""#))
        #expect(try WireMessage.decode(line: line.dropLast()) == msg)
    }

    /// Segment slices are top-level keys of the snapshot (`snapshot.clipboard`, …), and
    /// cannot replace the store's own fields.
    @Test func snapshotSegmentsAreFlattened() throws {
        struct Slice: Encodable { let count: Int; let ratio: Float; let note: String? }
        var snap = StatusSnapshot(aggregate: .none, sessions: [], permissions: [], debug: true)
        snap.setSegment("example", Slice(count: 2, ratio: 0.35, note: nil))
        snap.setSegment("debug", Slice(count: 9, ratio: 0, note: nil))   // reserved: ignored
        let line = try WireMessage(kind: .statusReply, snapshot: snap).encodedLine()
        let s = String(decoding: line, as: UTF8.self)
        #expect(s.contains(#""debug":true"#))
        #expect(s.contains(#""example":{"count":2,"ratio":0.35}"#))
        let back = try WireMessage.decode(line: line.dropLast()).snapshot
        #expect(back == snap)
        #expect(back?.segments.keys.sorted() == ["example"])
    }

    @Test func wireRoundTrip() throws {
        let hook: JSONValue = .object([
            "hook_event_name": .string("PermissionRequest"),
            "session_id": .string("abc"),
            "tool_input": .object(["command": .string("ls -la /tmp"), "timeout": .number(5), "bg": .bool(false)]),
            "list": .array([.null, .string("x")]),
        ])
        let msg = WireMessage(kind: .permission, id: "id-1", hook: hook, configDir: "/Users/u/.claude-work",
                              configDirSource: .env, envConfigDir: "/Users/u/.claude-work", pid: 123)
        let line = try msg.encodedLine()
        #expect(line.last == 0x0A)
        #expect(!line.dropLast().contains(0x0A))  // exactly one line
        let back = try WireMessage.decode(line: line.dropLast())
        #expect(back == msg)
        let s = String(decoding: line, as: UTF8.self)
        #expect(s.contains("\"kind\":\"permission\""))
        #expect(s.contains("\"config_dir\":\"/Users/u/.claude-work\""))
        #expect(s.contains("\"config_dir_source\":\"env\""))
    }

    @Test func multilineCommandStaysOneLine() throws {
        let msg = WireMessage(kind: .event, hook: .object(["x": .string("a\nb\nc")]))
        let line = try msg.encodedLine()
        #expect(line.filter { $0 == 0x0A }.count == 1)
    }

    @Test func decisionKinds() throws {
        let d = try WireMessage.decode(line: Data(#"{"kind":"decision","id":"q","behavior":"deny"}"#.utf8))
        #expect(d.kind == .decision && d.id == "q" && d.behavior == "deny")
        let dbg = try WireMessage.decode(line: Data(#"{"kind":"debug-answer","behavior":"allow"}"#.utf8))
        #expect(dbg.kind == .debugAnswer)
        #expect(throws: (any Error).self) { try WireMessage.decode(line: Data(#"{"kind":"nope"}"#.utf8)) }
    }

    @Test func allowOutputShape() throws {
        let obj = try JSONSerialization.jsonObject(with: PermissionDecision.allow.hookOutput()) as! [String: Any]
        let hso = obj["hookSpecificOutput"] as! [String: Any]
        #expect(hso["hookEventName"] as? String == "PermissionRequest")
        let decision = hso["decision"] as! [String: Any]
        #expect(decision["behavior"] as? String == "allow")
        #expect(decision.count == 1)  // no message / updatedInput / updatedPermissions on allow
        #expect(obj.count == 1)
    }

    @Test func denyOutputShape() throws {
        let obj = try JSONSerialization.jsonObject(with: PermissionDecision.deny.hookOutput()) as! [String: Any]
        let decision = (obj["hookSpecificOutput"] as! [String: Any])["decision"] as! [String: Any]
        #expect(decision["behavior"] as? String == "deny")
        #expect((decision["message"] as? String)?.isEmpty == false)
        #expect(decision["interrupt"] == nil)
    }

    @Test func toolSummaries() {
        func sum(_ tool: String, _ input: [String: JSONValue], _ n: Int = 90) -> String {
            ToolSummary.summarize(toolName: tool, input: .object(input), maxLength: n)
        }
        #expect(sum("Bash", ["command": .string("git   status\n && ls")]) == "git status && ls")
        #expect(sum("Edit", ["file_path": .string("/a/b/c/d.swift")]) == "c/d.swift")
        #expect(sum("WebFetch", ["url": .string("https://x.y/z")]) == "https://x.y/z")
        #expect(sum("Bash", ["command": .string(String(repeating: "x", count: 200))], 20).count == 20)
        #expect(sum("Bash", ["command": .string(String(repeating: "x", count: 200))], 20).hasSuffix("…"))
        #expect(sum("mcp__github__create_issue", ["title": .string("Bug")]) == "github_create_issue Bug")
        #expect(sum("Unknown", [:]) == "")
    }

    @Test func transcriptTokens() {
        let lines = [
            #"{"type":"user","message":{"role":"user","content":"hi"}}"#,
            #"{"type":"assistant","message":{"usage":{"input_tokens":10,"cache_read_input_tokens":1000,"cache_creation_input_tokens":5,"output_tokens":7}}}"#,
            #"{"type":"assistant","isSidechain":true,"message":{"usage":{"input_tokens":99999}}}"#,
            #"not json"#,
            "",
        ].joined(separator: "\n")
        #expect(TranscriptTokens.contextTokens(jsonlTail: Data(lines.utf8)) == 1015)
        #expect(TranscriptTokens.contextTokens(jsonlTail: Data()) == nil)
        #expect(TranscriptTokens.format(176_412) == "176k")
        #expect(TranscriptTokens.format(1_234_567) == "1.2M")
        #expect(TranscriptTokens.format(950) == "950")
    }

    @Test func transcriptTokensFromFileTail() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("t.jsonl")
        var s = String(repeating: #"{"type":"user","message":{"content":"padding padding padding"}}"# + "\n", count: 2000)
        s += #"{"type":"assistant","message":{"usage":{"input_tokens":1,"cache_read_input_tokens":2,"cache_creation_input_tokens":3}}}"# + "\n"
        try s.write(to: f, atomically: true, encoding: .utf8)
        #expect(TranscriptTokens.contextTokens(transcriptPath: f.path, tailBytes: 4096) == 6)
        #expect(TranscriptTokens.contextTokens(transcriptPath: dir.appendingPathComponent("missing").path) == nil)
    }
}
