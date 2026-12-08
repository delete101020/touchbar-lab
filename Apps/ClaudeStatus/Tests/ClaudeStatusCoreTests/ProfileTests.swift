import Foundation
import Testing
@testable import ClaudeStatusCore

@Suite struct ProfileTests {
    @Test(arguments: [
        ("/Users/u/.claude", "default"),
        ("/Users/u/.claude/", "default"),
        ("/Users/u/.claude-work", "work"),
        ("/Users/u/.claude-personal", "personal"),
        ("/Users/u/.claude-my-team", "my-team"),
        ("/tmp/somewhere/cfg", "cfg"),
        ("/Users/u/.config-x", "config-x"),
    ])
    func labels(path: String, label: String) {
        #expect(Profile(configDir: path).label == label)
    }

    @Test func normalization() {
        #expect(Profile(configDir: "/Users/u/.claude-work/").configDir == "/Users/u/.claude-work")
        #expect(Profile(configDir: "/Users/u/x/../.claude-work").configDir == "/Users/u/.claude-work")
        #expect(Profile(configDir: "~/.claude").configDir == NSHomeDirectory() + "/.claude")
        #expect(Profile(configDir: "/a/.claude/") == Profile(configDir: "/a/.claude"))
    }

    @Test func transcriptDerivation() {
        #expect(ProfileDetector.configDir(fromTranscriptPath: "/Users/u/.claude-work/projects/-Users-u-p/abc.jsonl") == "/Users/u/.claude-work")
        #expect(ProfileDetector.configDir(fromTranscriptPath: "/Users/u/.claude/projects/-Users-u-projects-x/abc.jsonl") == "/Users/u/.claude")
        #expect(ProfileDetector.configDir(fromTranscriptPath: "/tmp/no-projects-here.jsonl") == nil)
        #expect(ProfileDetector.configDir(fromTranscriptPath: "") == nil)
    }

    @Test func detectionPrecedence() {
        let t = "/Users/u/.claude-personal/projects/p/s.jsonl"
        // env wins
        let (p1, s1) = ProfileDetector.detect(environment: ["CLAUDE_CONFIG_DIR": "/Users/u/.claude-work"], transcriptPath: t, home: "/Users/u")
        #expect(p1.label == "work" && s1 == .env)
        // tilde in env
        let (p1b, _) = ProfileDetector.detect(environment: ["CLAUDE_CONFIG_DIR": "~/.claude-work"], transcriptPath: nil, home: "/Users/u")
        #expect(p1b.configDir == "/Users/u/.claude-work")
        // empty env falls through to the transcript
        let (p2, s2) = ProfileDetector.detect(environment: ["CLAUDE_CONFIG_DIR": ""], transcriptPath: t, home: "/Users/u")
        #expect(p2.label == "personal" && s2 == .transcript)
        // nothing -> ~/.claude
        let (p3, s3) = ProfileDetector.detect(environment: [:], transcriptPath: nil, home: "/Users/u")
        #expect(p3.configDir == "/Users/u/.claude" && p3.isDefault && s3 == .fallback)
    }

    @Test func compositeKeysDontCollide() {
        var store = SessionStore()
        let home = Profile(configDir: "/Users/u/.claude")
        let work = Profile(configDir: "/Users/u/.claude-work")
        let json: (String) -> HookEvent = { name in
            HookEvent(json: .object(["hook_event_name": .string(name), "session_id": .string("same-id"), "cwd": .string("/p/x")]))!
        }
        store.apply(json("UserPromptSubmit"), profile: home, pid: nil)
        store.apply(json("Stop"), profile: work, pid: nil)
        #expect(store.sessions.count == 2)
        #expect(store.state(of: SessionKey(profile: home, sessionId: "same-id")) == .working)
        #expect(store.state(of: SessionKey(profile: work, sessionId: "same-id")) == .done)
        // Ending one profile's session leaves the other.
        store.apply(json("SessionEnd"), profile: work, pid: nil)
        #expect(store.sessions.count == 1)
        #expect(SessionKey(profile: home, sessionId: "a") != SessionKey(profile: work, sessionId: "a"))
    }

    @Test func colorIndexIsStableAndDefaultIsZero() {
        let work = Profile(configDir: "/x/.claude-work")
        #expect(Profile(configDir: "/x/.claude").colorIndex(paletteSize: 8) == 0)
        #expect(work.colorIndex(paletteSize: 8) == Profile(configDir: "/elsewhere/.claude-work").colorIndex(paletteSize: 8))
        #expect((1..<8).contains(work.colorIndex(paletteSize: 8)))
        #expect(Profile(configDir: "/x/.claude-personal").colorIndex(paletteSize: 8) != 0)
    }

    @Test func profileOrderingDefaultFirst() {
        let ps = [Profile(configDir: "/x/.claude-work"), Profile(configDir: "/x/.claude"), Profile(configDir: "/x/.claude-personal")]
        #expect(ps.sorted().map(\.label) == ["default", "personal", "work"])
    }
}
