import AppKit
import ApplicationServices
import ClaudeStatusCore
import Security
import ServiceManagement

/// Read-only facts about how the app runs on this machine, for the Setup section and the
/// `setup` status slice, plus the one login-item call made when the user clicks it.
@MainActor
enum SystemFacts {
    /// Running from an .app bundle (vs the bare binary under .build).
    static var isBundle: Bool { Bundle.main.bundlePath.hasSuffix(".app") }

    static var accessibilityTrusted: Bool { AXIsProcessTrusted() }

    /// Our own code signature (does not change while running, so computed once).
    static let signing: SigningInfo = readSigning()

    private static func readSigning() -> SigningInfo {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else {
            return SigningInfo(kind: .unknown, isBundle: isBundle)
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
            return SigningInfo(kind: .unknown, isBundle: isBundle)
        }
        var info: CFDictionary?
        let st = SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        if st == errSecCSUnsigned { return SigningInfo(kind: .unsigned, isBundle: isBundle) }
        guard st == errSecSuccess, let dict = info as? [String: Any] else {
            return SigningInfo(kind: .unknown, isBundle: isBundle)
        }
        let identifier = dict[kSecCodeInfoIdentifier as String] as? String
        let flags = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let certs = dict[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        // kSecCodeSignatureAdhoc = 0x0002 (also set for linker-signed binaries).
        if flags & 0x0002 != 0 || certs.isEmpty {
            return SigningInfo(kind: .adhoc, identifier: identifier, isBundle: isBundle)
        }
        let name = certs.first.flatMap { SecCertificateCopySubjectSummary($0) as String? }
        return SigningInfo(kind: .identity, identifier: identifier, authority: name, isBundle: isBundle)
    }

    // MARK: Login item

    /// Real state. Querying `status` only reads; nothing is registered here.
    static var loginItem: LoginItemState {
        guard isBundle else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notFound:
            return launchAgentInstalled ? .launchAgent : .notFound
        case .notRegistered:
            return launchAgentInstalled ? .launchAgent : .notRegistered
        @unknown default: return .notFound
        }
    }

    static var launchAgentInstalled: Bool { FileManager.default.fileExists(atPath: Paths.launchAgentPath) }

    /// Runs the menu item's action. ONLY called from the "Launch at Login" menu item, i.e.
    /// when the user clicks it.
    static func perform(_ action: LoginItemMenu.Action) {
        do {
            switch action {
            case .register:
                try SMAppService.mainApp.register()
                log("login item: registered (status now \(SMAppService.mainApp.status.rawValue))")
            case .unregister:
                try SMAppService.mainApp.unregister()
                log("login item: unregistered")
            case .openSettings:
                SMAppService.openSystemSettingsLoginItems()
            case .none:
                break
            }
        } catch {
            log("login item: \(action) FAILED: \(error)")
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        }
    }

    // MARK: Setup report

    static func setupReport(config: ConfigManager) -> SetupReport {
        let hooks = HookScanner.discoverProfiles(home: NSHomeDirectory()).map { HookScanner.scan(configDir: $0) }
        return SetupStatus.evaluate(SetupInputs(hooks: hooks, accessibilityTrusted: accessibilityTrusted, signing: signing,
                                                loginItem: loginItem, config: config.health, configPath: config.path))
    }
}
