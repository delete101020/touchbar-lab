import Foundation

/// The "Launch at Login" menu item for each state (the system call itself lives in the
/// app, and runs only when the user clicks the item).
public struct LoginItemMenu: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// SMAppService.mainApp.register()
        case register
        /// SMAppService.mainApp.unregister()
        case unregister
        /// SMAppService.openSystemSettingsLoginItems()
        case openSettings
        case none
    }

    public var title: String
    public var checked: Bool
    public var enabled: Bool
    public var action: Action
    /// Shown as a disabled line under the item (why it is off / what to do).
    public var note: String?

    public static func make(_ state: LoginItemState) -> LoginItemMenu {
        switch state {
        case .enabled:
            return LoginItemMenu(title: "Launch at Login", checked: true, enabled: true, action: .unregister, note: nil)
        case .notRegistered:
            return LoginItemMenu(title: "Launch at Login", checked: false, enabled: true, action: .register, note: nil)
        case .notFound:
            return LoginItemMenu(title: "Launch at Login", checked: false, enabled: true, action: .register,
                                 note: "macOS does not know this app as a login item yet")
        case .requiresApproval:
            return LoginItemMenu(title: "Launch at Login (approve in System Settings…)", checked: false, enabled: true,
                                 action: .openSettings,
                                 note: "Waiting for approval in System Settings › General › Login Items & Extensions")
        case .unavailable:
            return LoginItemMenu(title: "Launch at Login", checked: false, enabled: false, action: .none,
                                 note: "Only for the bundled app: run scripts/bundle-app and start it from ~/Applications")
        case .launchAgent:
            return LoginItemMenu(title: "Launch at Login (LaunchAgent)", checked: true, enabled: false, action: .none,
                                 note: "Installed by scripts/login-agent; remove with scripts/login-agent uninstall")
        }
    }
}
