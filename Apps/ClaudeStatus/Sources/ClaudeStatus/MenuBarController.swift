import AppKit
import ApplicationServices
import ClaudeStatusCore
import FocusCore

/// Minimal menu bar status item: aggregate glyph + count, session list, Quit.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let touchBar: TouchBarController
    private let clipboard: ClipboardController
    private let focus: FocusController
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()

    init(model: AppModel, touchBar: TouchBarController, clipboard: ClipboardController, focus: FocusController) {
        self.model = model
        self.touchBar = touchBar
        self.clipboard = clipboard
        self.focus = focus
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
            mi.isEnabled = touchBar.availability.systemModal
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        let clip = NSMenuItem(title: "Clipboard History  (\(ClipboardController.hotKeyDescription))", action: #selector(toggleClipboard), keyEquivalent: "")
        clip.target = self
        clip.isEnabled = touchBar.availability.systemModal
        menu.addItem(clip)
        if clipboard.isPrivate {
            let d = NSMenuItem(title: "Clipboard: watching PRIVATE debug pasteboard", action: nil, keyEquivalent: "")
            d.isEnabled = false
            menu.addItem(d)
        }
        if clipboard.accessibilityTrusted {
            let a = NSMenuItem(title: "Paste on tap: enabled", action: nil, keyEquivalent: "")
            a.isEnabled = false
            menu.addItem(a)
        } else {
            // Only shows the standard system prompt when the user clicks it.
            let a = NSMenuItem(title: "Enable Paste on Tap (Accessibility)…", action: #selector(requestAccessibility), keyEquivalent: "")
            a.target = self
            menu.addItem(a)
        }
        menu.addItem(.separator())
        addFocusItems(to: menu)
        menu.addItem(.separator())
        let api = NSMenuItem(title: touchBar.availability.isFullyAvailable ? "Touch Bar APIs: available" : "Touch Bar APIs: MISSING (see log)",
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

    @objc private func showBar() { touchBar.show(auto: false) }
    @objc private func hideBar() { touchBar.hide() }
    // MARK: Focus sounds

    private func addFocusItems(to menu: NSMenu) {
        var stateText: String
        switch focus.state {
        case .stopped: stateText = "stopped"
        case .playing, .dipping: stateText = "playing \(focus.prefs.sound.rawValue)"
        case .ducked: stateText = "ducked (Claude permission request)"
        case .pausedForMeeting: stateText = "paused for meeting"
        }
        if let r = focus.remaining { stateText += " · \(FocusTimer.format(r)) left" }
        if focus.silent { stateText += " · SILENT debug" }
        let header = NSMenuItem(title: "Focus Sounds — \(stateText)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        let play = NSMenuItem(title: focus.userPlaying ? "Stop  (\(FocusController.hotKeyDescription))" : "Play  (\(FocusController.hotKeyDescription))",
                              action: #selector(toggleFocus), keyEquivalent: "")
        play.target = self
        menu.addItem(play)

        let sound = NSMenuItem(title: "Sound", action: nil, keyEquivalent: "")
        let soundMenu = NSMenu()
        for k in NoiseKind.allCases {
            let mi = NSMenuItem(title: "\(k.title) noise", action: #selector(pickSound(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = k.rawValue
            mi.state = focus.prefs.sound == k ? .on : .off
            soundMenu.addItem(mi)
        }
        sound.submenu = soundMenu
        menu.addItem(sound)

        let timer = NSMenuItem(title: "Timer", action: nil, keyEquivalent: "")
        let timerMenu = NSMenu()
        for m in [0] + FocusTimer.choices {
            let mi = NSMenuItem(title: m == 0 ? "None" : "\(m) minutes", action: #selector(pickTimer(_:)), keyEquivalent: "")
            mi.target = self
            mi.tag = m
            mi.state = (focus.timer.minutes.map { Int($0) } ?? 0) == m ? .on : .off
            timerMenu.addItem(mi)
        }
        timer.submenu = timerMenu
        menu.addItem(timer)

        let volume = NSMenuItem(title: "Volume (\(Int((focus.prefs.volume * 100).rounded()))%)", action: nil, keyEquivalent: "")
        let volumeMenu = NSMenu()
        for v in [10, 25, 50, 75, 100] {
            let mi = NSMenuItem(title: "\(v)%", action: #selector(pickVolume(_:)), keyEquivalent: "")
            mi.target = self
            mi.tag = v
            mi.state = Int((focus.prefs.volume * 100).rounded()) == v ? .on : .off
            volumeMenu.addItem(mi)
        }
        volume.submenu = volumeMenu
        menu.addItem(volume)

        let show = NSMenuItem(title: "Focus Sounds on Touch Bar", action: #selector(showFocusBar), keyEquivalent: "")
        show.target = self
        show.isEnabled = touchBar.availability.systemModal
        menu.addItem(show)
    }

    @objc private func toggleFocus() { focus.toggle(via: "menu") }
    @objc private func showFocusBar() { touchBar.enterFocusMode(via: "menu") }
    @objc private func pickSound(_ sender: NSMenuItem) {
        if let k = (sender.representedObject as? String).flatMap(NoiseKind.init(rawValue:)) { focus.setSound(k, via: "menu") }
    }
    @objc private func pickTimer(_ sender: NSMenuItem) {
        focus.setTimer(minutes: sender.tag == 0 ? nil : Double(sender.tag), via: "menu")
    }
    @objc private func pickVolume(_ sender: NSMenuItem) {
        focus.setVolume(Double(sender.tag) / 100, final: true, via: "menu")
    }

    @objc private func toggleClipboard() { touchBar.toggleClipboardMode(via: "menu") }
    @objc private func requestAccessibility() { clipboard.requestAccessibility() }
    @objc private func openLog() { NSWorkspace.shared.open(URL(fileURLWithPath: Paths.logPath)) }
    @objc private func quit() { NSApp.terminate(nil) }
}
