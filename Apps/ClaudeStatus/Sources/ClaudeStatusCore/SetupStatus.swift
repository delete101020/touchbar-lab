import Foundation

// Read-only checks behind the menu's "Setup" section and the `setup` slice of `status`.
// Nothing here changes the machine: settings.json files are only read, and the system
// facts (Accessibility, signature, login item) are gathered by the app and passed in.

/// Our hooks in one Claude Code profile's settings.json (same rules as scripts/install-hooks).
public struct HookInstall: Codable, Equatable, Sendable {
    public var profile: String
    public var configDir: String
    /// settings.json could be read and parsed.
    public var readable: Bool
    /// Events with a handler running claude-status-hook.
    public var events: [String]
    /// Distinct hook binaries those handlers run.
    public var commands: [String]
    /// Of `commands`, the ones that are missing or not executable.
    public var missing: [String]

    public var installed: Bool { !events.isEmpty }
    public var hasPermissionHook: Bool { events.contains(HookScanner.permissionEvent) }
    /// Status events not covered (all present = complete).
    public var missingStatusEvents: [String] { HookScanner.statusEvents.filter { !events.contains($0) } }
}

public enum HookScanner {
    public static let marker = "claude-status-hook"
    public static let statusEvents = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
                                      "PostToolUseFailure", "Notification", "Stop", "StopFailure", "SessionEnd"]
    public static let permissionEvent = "PermissionRequest"

    /// `~/.claude` and every `~/.claude-*` directory that holds a settings.json.
    public static func discoverProfiles(home: String) -> [String] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: home)) ?? []).filter { $0.hasPrefix(".claude-") }.sorted()
        return ([".claude"] + names)
            .map { (home as NSString).appendingPathComponent($0) }
            .filter { dir in
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: dir, isDirectory: &isDir) && isDir.boolValue
                    && fm.fileExists(atPath: (dir as NSString).appendingPathComponent("settings.json"))
            }
    }

    /// Reads (never writes) `<configDir>/settings.json`.
    public static func scan(configDir: String,
                            isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> HookInstall {
        var r = HookInstall(profile: Profile(configDir: configDir).label, configDir: configDir,
                            readable: false, events: [], commands: [], missing: [])
        let path = (configDir as NSString).appendingPathComponent("settings.json")
        guard let data = FileManager.default.contents(atPath: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return r }
        r.readable = true
        guard let hooks = obj["hooks"] as? [String: Any] else { return r }
        var events: [String] = [], commands: [String] = []
        for (event, groups) in hooks {
            for g in (groups as? [Any]) ?? [] {
                for h in ((g as? [String: Any])?["hooks"] as? [Any]) ?? [] {
                    guard let h = h as? [String: Any] else { continue }
                    let command = h["command"] as? String ?? ""
                    let args = (h["args"] as? [Any])?.map { "\($0)" } ?? []
                    guard (command + " " + args.joined(separator: " ")).contains(marker) else { continue }
                    if !events.contains(event) { events.append(event) }
                    // The executable: the command itself (exec form) or, for a shell
                    // command line, its first word that names our binary.
                    let exe = command.contains(marker)
                        ? (command.split(separator: " ").map(String.init).first { $0.contains(marker) } ?? command)
                        : command
                    if !exe.isEmpty, !commands.contains(exe) { commands.append(exe) }
                }
            }
        }
        r.events = events.sorted()
        r.commands = commands
        r.missing = commands.filter { !isExecutable(($0 as NSString).expandingTildeInPath) }
        return r
    }
}

/// How the running app is signed.
public enum SigningKind: String, Codable, Sendable {
    /// Signed with a certificate (e.g. the one scripts/setup-signing creates): a stable
    /// designated requirement, so privacy grants survive rebuilds.
    case identity
    /// Ad-hoc (or linker-signed): the requirement is the code hash, so each build is new to macOS.
    case adhoc
    case unsigned
    case unknown
}

public struct SigningInfo: Codable, Equatable, Sendable {
    public var kind: SigningKind
    public var identifier: String?
    /// Common name of the signing certificate, for `.identity`.
    public var authority: String?
    /// Running from an .app bundle (vs the bare binary in .build).
    public var isBundle: Bool

    public init(kind: SigningKind, identifier: String? = nil, authority: String? = nil, isBundle: Bool) {
        self.kind = kind; self.identifier = identifier; self.authority = authority; self.isBundle = isBundle
    }
}

/// Launch-at-login, as SMAppService (or our LaunchAgent fallback) reports it.
public enum LoginItemState: String, Codable, Sendable {
    case enabled
    case requiresApproval = "requires-approval"
    case notRegistered = "not-registered"
    case notFound = "not-found"
    /// The bare debug binary: not an app bundle, so there is nothing to register.
    case unavailable
    /// scripts/login-agent installed a LaunchAgent plist instead.
    case launchAgent = "launch-agent"
}

public enum ConfigHealth: Codable, Equatable, Sendable {
    case ok(warnings: Int)
    case missing
    case error(String)
}

public struct SetupLine: Codable, Equatable, Sendable {
    public var check: String
    public var ok: Bool
    public var text: String
    /// What to run or click; nil when ok.
    public var fix: String?
}

public struct SetupReport: Codable, Equatable, Sendable {
    public var lines: [SetupLine]
    public var allOK: Bool { lines.allSatisfy(\.ok) }
}

public struct SetupInputs: Sendable {
    public var hooks: [HookInstall]
    public var accessibilityTrusted: Bool
    public var signing: SigningInfo
    public var loginItem: LoginItemState
    public var config: ConfigHealth
    public var configPath: String

    public init(hooks: [HookInstall], accessibilityTrusted: Bool, signing: SigningInfo, loginItem: LoginItemState,
                config: ConfigHealth, configPath: String) {
        self.hooks = hooks; self.accessibilityTrusted = accessibilityTrusted; self.signing = signing
        self.loginItem = loginItem; self.config = config; self.configPath = configPath
    }
}

public enum SetupStatus {
    static let scripts = "Apps/ClaudeStatus/scripts"

    public static func evaluate(_ i: SetupInputs) -> SetupReport {
        var lines: [SetupLine] = []

        // Hooks, per profile.
        if i.hooks.isEmpty {
            lines.append(SetupLine(check: "hooks", ok: false, text: "Hooks: no Claude Code profile found (~/.claude*/settings.json)",
                                   fix: "run Claude Code once, then \(scripts)/install-hooks --all --dry-run"))
        }
        for h in i.hooks {
            let name = "Hooks [\(h.profile)]"
            if !h.readable {
                lines.append(SetupLine(check: "hooks:\(h.profile)", ok: false, text: "\(name): settings.json unreadable",
                                       fix: "fix the JSON in \(h.configDir)/settings.json"))
            } else if !h.installed {
                lines.append(SetupLine(check: "hooks:\(h.profile)", ok: false, text: "\(name): not installed",
                                       fix: "run \(scripts)/install-hooks --config-dir \(h.configDir) --dry-run, then without --dry-run"))
            } else if !h.missing.isEmpty {
                lines.append(SetupLine(check: "hooks:\(h.profile)", ok: false,
                                       text: "\(name): installed, but \(h.missing.joined(separator: ", ")) is missing",
                                       fix: "run \(scripts)/bundle-app (or re-run install-hooks --config-dir \(h.configDir))"))
            } else if !h.missingStatusEvents.isEmpty {
                lines.append(SetupLine(check: "hooks:\(h.profile)", ok: false,
                                       text: "\(name): partly installed (no \(h.missingStatusEvents.joined(separator: ", ")))",
                                       fix: "re-run \(scripts)/install-hooks --config-dir \(h.configDir)"))
            } else {
                lines.append(SetupLine(check: "hooks:\(h.profile)", ok: true,
                                       text: "\(name): installed\(h.hasPermissionHook ? "" : " (status only, no Allow/Deny)")", fix: nil))
            }
        }

        // Accessibility (paste on tap).
        lines.append(i.accessibilityTrusted
            ? SetupLine(check: "accessibility", ok: true, text: "Accessibility: allowed (paste on tap)", fix: nil)
            : SetupLine(check: "accessibility", ok: false, text: "Accessibility: not allowed (taps copy only)",
                        fix: "click \"Enable Paste on Tap (Accessibility)…\" in this menu, then turn ClaudeStatus on in System Settings › Privacy & Security › Accessibility"))

        // Signing.
        let s = i.signing
        if !s.isBundle {
            lines.append(SetupLine(check: "signing", ok: false, text: "Signing: running the bare build binary (not an app bundle)",
                                   fix: "run \(scripts)/bundle-app and start ~/Applications/ClaudeStatus.app"))
        } else {
            switch s.kind {
            case .identity:
                lines.append(SetupLine(check: "signing", ok: true,
                                       text: "Signing: stable (\(s.authority ?? "certificate"))", fix: nil))
            case .adhoc, .unsigned, .unknown:
                lines.append(SetupLine(check: "signing", ok: false,
                                       text: "Signing: \(s.kind == .adhoc ? "ad-hoc" : s.kind.rawValue) (grants reset on every rebuild)",
                                       fix: "run \(scripts)/setup-signing once, then \(scripts)/bundle-app"))
            }
        }

        // Launch at login.
        switch i.loginItem {
        case .enabled:
            lines.append(SetupLine(check: "login", ok: true, text: "Launch at login: on", fix: nil))
        case .launchAgent:
            lines.append(SetupLine(check: "login", ok: true, text: "Launch at login: on (LaunchAgent)", fix: nil))
        case .requiresApproval:
            lines.append(SetupLine(check: "login", ok: false, text: "Launch at login: waiting for approval",
                                   fix: "turn ClaudeStatus on in System Settings › General › Login Items & Extensions"))
        case .notRegistered, .notFound:
            lines.append(SetupLine(check: "login", ok: false, text: "Launch at login: off",
                                   fix: "click \"Launch at Login\" below (or \(scripts)/login-agent install)"))
        case .unavailable:
            lines.append(SetupLine(check: "login", ok: false, text: "Launch at login: unavailable (bare build binary)",
                                   fix: "run \(scripts)/bundle-app and start ~/Applications/ClaudeStatus.app"))
        }

        // Config.
        switch i.config {
        case .ok(let w):
            lines.append(SetupLine(check: "config", ok: true,
                                   text: "Config: loaded\(w > 0 ? " (\(w) warning\(w == 1 ? "" : "s"), see log)" : "")", fix: nil))
        case .missing:
            lines.append(SetupLine(check: "config", ok: true, text: "Config: defaults (no file)", fix: nil))
        case .error(let e):
            lines.append(SetupLine(check: "config", ok: false, text: "Config: ERROR, using defaults (\(e))",
                                   fix: "fix \(i.configPath), then click \"Reload Config\""))
        }
        return SetupReport(lines: lines)
    }
}
