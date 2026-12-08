import BarConfig
import Foundation
import Testing
@testable import ClaudeStatusCore

@Suite struct AppSettingsTests {
    @Test func defaultsMatchTheBuiltInValues() {
        let d = ConfigDocument.empty()
        let s = AppSettings.read(d.root)
        #expect(s == AppSettings())
        #expect(s.armDelay == 0.4)
        #expect(s.idleExpiry == 3 * 3600)
        #expect(s.hardExpiry == 12 * 3600)
        #expect(s.pruneInterval == 15)
        #expect(d.issues.isEmpty)
    }

    @Test func armDelayCanBeRaisedButNeverLowered() {
        #expect(AppSettings.read(ConfigDocument.parse(#"{"permission": {"armDelaySeconds": 1.5}}"#).root).armDelay == 1.5)
        for low in ["0", "0.1", "0.39", "-5"] {
            let d = ConfigDocument.parse(#"{"permission": {"armDelaySeconds": \#(low)}}"#)
            #expect(AppSettings.read(d.root).armDelay == 0.4, "\(low)")
            #expect(d.issues.count == 1)
        }
        #expect(AppSettings.read(ConfigDocument.parse(#"{"permission": {"armDelaySeconds": 60}}"#).root).armDelay == 5)
        // Wrong type: default (the floor), not zero.
        #expect(AppSettings.read(ConfigDocument.parse(#"{"permission": {"armDelaySeconds": "0"}}"#).root).armDelay == 0.4)
    }

    @Test func theFloorHoldsForAnyCaller() {
        #expect(AppSettings.effectiveArmDelay(0) == 0.4)
        #expect(AppSettings.effectiveArmDelay(-1) == 0.4)
        #expect(AppSettings.effectiveArmDelay(.nan) == 0.4)
        #expect(AppSettings.effectiveArmDelay(-.infinity) == 0.4)
        #expect(AppSettings.effectiveArmDelay(2) == 2)
    }

    @Test func nothingInConfigEnablesDebugOrAutoAllow() {
        let d = ConfigDocument.parse(#"""
        {"debug": true, "autoAllow": true, "allowWithoutAccessibility": true,
         "permission": {"autoAllow": true, "debug": true, "armDelaySeconds": 0}}
        """#)
        let s = AppSettings.read(d.root)
        #expect(s.armDelay == 0.4)
        #expect(Set(d.unknownKeys()) == ["debug", "autoAllow", "allowWithoutAccessibility",
                                          "permission.autoAllow", "permission.debug"])
    }

    @Test func sessionTimesAreClampedAndOrdered() {
        let d = ConfigDocument.parse(#"{"sessions": {"idleExpiryMinutes": 60, "hardExpiryMinutes": 30, "pruneIntervalSeconds": 1}}"#)
        let s = AppSettings.read(d.root)
        #expect(s.idleExpiry == 3600)
        #expect(s.hardExpiry == 3600)   // raised to the idle expiry
        #expect(s.pruneInterval == 5)
        #expect(d.issues.count == 2)
    }

    @Test func configPathsAreSeparateForDebug() {
        #expect(Paths.configPath(debug: false).hasSuffix("/config.json"))
        #expect(Paths.configPath(debug: true).hasSuffix("/config-debug.json"))
    }
}

@Suite struct SetupStatusTests {
    private func tempHome() throws -> String {
        let d = (NSTemporaryDirectory() as NSString).appendingPathComponent("cs-setup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }

    private func write(_ home: String, _ profile: String, _ json: String) throws {
        let dir = (home as NSString).appendingPathComponent(profile)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try json.write(toFile: (dir as NSString).appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
    }

    private func ourHooks(_ cmd: String, permission: Bool = true) -> String {
        var events = HookScanner.statusEvents.map { #""\#($0)": [{"hooks": [{"type": "command", "command": "\#(cmd)", "args": []}]}]"# }
        if permission {
            events.append(#""PermissionRequest": [{"hooks": [{"type": "command", "command": "\#(cmd)", "args": ["--timeout", "30"]}]}]"#)
        }
        events.append(#""PreToolUseX": [{"hooks": [{"type": "command", "command": "rtk hook claude"}]}]"#)
        return #"{"model": "x", "hooks": {\#(events.joined(separator: ", "))}}"#
    }

    @Test func discoversProfilesLikeInstallHooks() throws {
        let home = try tempHome()
        try write(home, ".claude", "{}")
        try write(home, ".claude-work", "{}")
        try FileManager.default.createDirectory(atPath: home + "/.claude-empty", withIntermediateDirectories: true)
        try write(home, "claude-not", "{}")
        let found = HookScanner.discoverProfiles(home: home).map { ($0 as NSString).lastPathComponent }
        #expect(found == [".claude", ".claude-work"])
    }

    @Test func scanFindsOurHooksAndMissingBinaries() throws {
        let home = try tempHome()
        try write(home, ".claude", ourHooks("/Apps/ClaudeStatus.app/Contents/MacOS/claude-status-hook"))
        try write(home, ".claude-work", ourHooks("/x/claude-status-hook", permission: false))
        try write(home, ".claude-personal", #"{"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "rtk hook claude"}]}]}}"#)
        try write(home, ".claude-broken", "{ nope")
        let exists: (String) -> Bool = { $0.hasPrefix("/Apps/") }
        let d = HookScanner.scan(configDir: home + "/.claude", isExecutable: exists)
        #expect(d.installed && d.hasPermissionHook && d.missing.isEmpty && d.missingStatusEvents.isEmpty)
        #expect(d.profile == "default")
        let w = HookScanner.scan(configDir: home + "/.claude-work", isExecutable: exists)
        #expect(w.installed && !w.hasPermissionHook)
        #expect(w.missing == ["/x/claude-status-hook"])
        let p = HookScanner.scan(configDir: home + "/.claude-personal", isExecutable: exists)
        #expect(p.readable && !p.installed)
        let b = HookScanner.scan(configDir: home + "/.claude-broken", isExecutable: exists)
        #expect(!b.readable)
    }

    @Test func scanOnlyReads() throws {
        let home = try tempHome()
        let text = ourHooks("/x/claude-status-hook")
        try write(home, ".claude", text)
        _ = HookScanner.scan(configDir: home + "/.claude")
        #expect(try String(contentsOfFile: home + "/.claude/settings.json", encoding: .utf8) == text)
    }

    private func inputs(hooks: [HookInstall] = [], ax: Bool = true, signing: SigningInfo = SigningInfo(kind: .identity, authority: "ClaudeStatus Local Signing", isBundle: true),
                        login: LoginItemState = .enabled, config: ConfigHealth = .ok(warnings: 0)) -> SetupInputs {
        SetupInputs(hooks: hooks, accessibilityTrusted: ax, signing: signing, loginItem: login, config: config, configPath: "/c/config.json")
    }

    private func hook(_ label: String, events: [String] = HookScanner.statusEvents + ["PermissionRequest"], missing: [String] = []) -> HookInstall {
        HookInstall(profile: label, configDir: "/h/.claude-\(label)", readable: true, events: events, commands: ["/b/claude-status-hook"], missing: missing)
    }

    @Test func everythingSetUpIsAllOK() {
        let r = SetupStatus.evaluate(inputs(hooks: [hook("work")]))
        #expect(r.allOK)
        #expect(r.lines.allSatisfy { $0.fix == nil })
    }

    @Test func everyLineThatIsNotOKSaysWhatToDo() {
        let r = SetupStatus.evaluate(inputs(
            hooks: [hook("a", events: []), hook("b", missing: ["/b/claude-status-hook"]), hook("c", events: ["Stop"])],
            ax: false, signing: SigningInfo(kind: .adhoc, isBundle: true), login: .notRegistered, config: .error("not valid JSON")))
        #expect(!r.allOK)
        for l in r.lines where !l.ok { #expect(l.fix?.isEmpty == false, "\(l.check)") }
        let byCheck = Dictionary(uniqueKeysWithValues: r.lines.map { ($0.check, $0) })
        #expect(byCheck["hooks:a"]?.fix?.contains("install-hooks --config-dir /h/.claude-a --dry-run") == true)
        #expect(byCheck["hooks:b"]?.text.contains("missing") == true)
        #expect(byCheck["hooks:c"]?.text.contains("partly") == true)
        #expect(byCheck["accessibility"]?.fix?.contains("Enable Paste on Tap") == true)
        #expect(byCheck["signing"]?.fix?.contains("setup-signing") == true)
        #expect(byCheck["login"]?.fix?.contains("Launch at Login") == true)
        #expect(byCheck["config"]?.fix?.contains("Reload Config") == true)
    }

    @Test func bareBinaryIsCalledOut() {
        let r = SetupStatus.evaluate(inputs(signing: SigningInfo(kind: .adhoc, isBundle: false), login: .unavailable))
        let signing = r.lines.first { $0.check == "signing" }!
        #expect(!signing.ok && signing.fix!.contains("bundle-app"))
        #expect(r.lines.first { $0.check == "login" }!.fix!.contains("bundle-app"))
    }

    @Test func noProfilesIsReported() {
        let r = SetupStatus.evaluate(inputs(hooks: []))
        #expect(r.lines.first?.check == "hooks" && r.lines.first?.ok == false)
    }

    @Test func snapshotCarriesTheSetupSlice() throws {
        var snap = StatusSnapshot(aggregate: .idle, sessions: [], permissions: [], debug: false)
        snap.setup = SetupStatus.evaluate(inputs(hooks: [hook("w")]))
        snap.setSegment("setup", ["x": 1])   // a segment can't take the key
        let data = try JSONEncoder().encode(snap)
        let back = try JSONDecoder().decode(StatusSnapshot.self, from: data)
        #expect(back == snap)
        #expect(back.segments["setup"] == nil)
        #expect(back.setup?.allOK == true)
    }
}

@Suite struct LoginItemMenuTests {
    @Test func itemReflectsTheRealState() {
        #expect(LoginItemMenu.make(.enabled).checked && LoginItemMenu.make(.enabled).action == .unregister)
        #expect(!LoginItemMenu.make(.notRegistered).checked && LoginItemMenu.make(.notRegistered).action == .register)
        #expect(LoginItemMenu.make(.requiresApproval).action == .openSettings)
        #expect(LoginItemMenu.make(.requiresApproval).note != nil)
    }

    @Test func bareBinaryDisablesTheToggleWithAReason() {
        let m = LoginItemMenu.make(.unavailable)
        #expect(!m.enabled && m.action == .none)
        #expect(m.note?.contains("bundle-app") == true)
    }

    @Test func launchAgentIsShownButNotToggledHere() {
        let m = LoginItemMenu.make(.launchAgent)
        #expect(m.checked && !m.enabled && m.action == .none)
        #expect(m.note?.contains("login-agent uninstall") == true)
    }
}
