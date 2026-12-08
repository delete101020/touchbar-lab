import AppKit
import ApplicationServices
import ClaudeStatusCore
import TouchBarKit

/// Minimal menu bar status item: aggregate glyph + count, session list, each segment's
/// section (BarHost.menuSections), Setup (read-only checks), config and login item, Quit.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let host: BarHost
    private let config: ConfigManager
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()

    init(model: AppModel, host: BarHost, config: ConfigManager) {
        self.model = model
        self.host = host
        self.config = config
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        refresh()
    }

    func refresh() {
        let store = model.store
        let agg = store.aggregate
        let title = NSMutableAttributedString(string: Style.glyph(for: agg),
                                              attributes: [.foregroundColor: Style.color(for: agg)])
        if !store.sessions.isEmpty {
            title.append(NSAttributedString(string: " \(store.sessions.count)"))
        }
        if !store.permissions.isEmpty {
            title.append(NSAttributedString(string: " !\(store.permissions.count)",
                                            attributes: [.foregroundColor: NSColor.systemRed]))
        }
        item.button?.attributedTitle = title
        item.button?.toolTip = "ClaudeStatus"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let store = model.store
        let header = NSMenuItem(title: "ClaudeStatus — \(store.sessions.count) session(s)\(model.debug ? "  [DEBUG]" : "")", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for s in store.orderedSessions {
            let st = store.state(of: s.key) ?? s.baseState
            var text = "[\(s.key.profile.label)] \(s.project) — \(st.label)"
            if let t = s.contextTokens { text += " · \(TranscriptTokens.format(t))" }
            let mi = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            mi.isEnabled = false
            let dot = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: Style.color(for: st)])
            dot.append(NSAttributedString(string: text, attributes: [.foregroundColor: NSColor.labelColor]))
            mi.attributedTitle = dot
            menu.addItem(mi)
        }
        if !store.permissions.isEmpty {
            menu.addItem(.separator())
            let p = NSMenuItem(title: "⚠ \(store.permissions.count) permission request(s) — answer on the Touch Bar", action: nil, keyEquivalent: "")
            p.isEnabled = false
            menu.addItem(p)
        }
        menu.addItem(.separator())
        // Two explicit items: the system close box can hide the bar without telling us.
        for (title, sel) in [("Show Touch Bar Panel", #selector(showBar)), ("Hide Touch Bar Panel", #selector(hideBar))] {
            let mi = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            mi.target = self
            mi.isEnabled = host.availability.systemModal
            menu.addItem(mi)
        }
        for section in host.menuSections() {
            menu.addItem(.separator())
            for item in section { menu.addItem(item) }
        }
        menu.addItem(.separator())
        addSetupSection()
        menu.addItem(.separator())
        let api = NSMenuItem(title: host.availability.isFullyAvailable ? "Touch Bar APIs: available" : "Touch Bar APIs: MISSING (see log)",
                             action: nil, keyEquivalent: "")
        api.isEnabled = false
        menu.addItem(api)
        let logItem = NSMenuItem(title: "Open Log", action: #selector(openLog), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit ClaudeStatus", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    /// Read-only checks; each line that isn't OK is followed by what to run or click.
    private func addSetupSection() {
        let report = SystemFacts.setupReport(config: config)
        menu.addItem(.label(report.allOK ? "Setup: all set" : "Setup"))
        for line in report.lines {
            menu.addItem(.label("\(line.ok ? "✓" : "⚠︎") \(line.text)"))
            if let fix = line.fix { menu.addItem(.label("      → \(fix)")) }
        }
        let login = LoginItemMenu.make(SystemFacts.loginItem)
        let action = login.action
        // Acts only when clicked (never at launch or from a test command).
        menu.addItem(ClosureMenuItem(title: login.title, state: login.checked ? .on : .off, enabled: login.enabled) { [weak self] in
            SystemFacts.perform(action)
            self?.refresh()
        })
        if let note = login.note { menu.addItem(.label("      \(note)")) }
        menu.addItem(ClosureMenuItem(title: "Reload Config") { [weak self] in self?.config.reload() })
        menu.addItem(ClosureMenuItem(title: "Open Config File") { [weak self] in
            guard let self else { return }
            let url = URL(fileURLWithPath: self.config.path)
            if FileManager.default.fileExists(atPath: url.path) {
                NSWorkspace.shared.open(url)
            } else {
                NSWorkspace.shared.open(url.deletingLastPathComponent())
            }
        })
    }

    @objc private func showBar() { host.show(auto: false) }
    @objc private func hideBar() { host.hide() }
    @objc private func openLog() { NSWorkspace.shared.open(URL(fileURLWithPath: Paths.logPath)) }
    @objc private func quit() { NSApp.terminate(nil) }
}
