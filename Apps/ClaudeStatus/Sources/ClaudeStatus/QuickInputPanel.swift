import AppKit

/// A one-line floating text input for segments that need typed text (the Touch Bar can't
/// take any). A small HUD panel near the top centre of the screen under the mouse; Return
/// commits, Esc cancels, losing focus cancels. One at a time: presenting a new one cancels
/// the open one.
///
/// Focus: the app is an accessory app (no Dock icon, normally never active). The panel is a
/// non-activating panel that can become key, and the app is activated only while it is
/// open, so keystrokes reach the field. On close the app hides the panel and hands
/// activation back to the app that was frontmost before (if it still runs).
///
/// It is never modal (no `runModal`, no event-loop nesting), so the Touch Bar keeps
/// working while it is open: a permission request that arrives still takes over the bar
/// and its Allow / Deny taps go through as usual. PRIVACY: nothing typed is logged.
@MainActor
final class QuickInputPanel: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    static let shared = QuickInputPanel()

    struct Request {
        /// Who asked (log lines, debug routing): a segment id.
        let owner: String
        let prompt: String
        let placeholder: String
        let onCommit: @MainActor (String) -> Void
        let onCancel: @MainActor () -> Void
    }

    private var panel: InputPanel?
    private var field: NSTextField?
    private var promptLabel: NSTextField?
    private var request: Request?
    private var previousApp: NSRunningApplication?
    /// Set once the panel actually became key, so the resign-key that may come with the
    /// activation itself does not cancel it.
    private var becameKey = false
    private var resignObserver: NSObjectProtocol?

    var isOpen: Bool { request != nil }
    var owner: String? { request?.owner }

    // MARK: Present / close

    func present(_ request: Request) {
        if let old = self.request {
            log("input: \(old.owner) panel replaced by \(request.owner)")
            finish(commit: nil, reactivatePrevious: false)
        }
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? previousApp : front
        self.request = request
        becameKey = false

        let p = panel ?? makePanel()
        promptLabel?.stringValue = request.prompt
        field?.placeholderString = request.placeholder
        field?.stringValue = ""
        position(p)

        // Cooperative activation (macOS 14+): honoured because the request follows the
        // user's own input (a Touch Bar tap or a hot key). If it is ever refused, the panel
        // is non-activating and can still become key.
        NSApp.activate()
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(field)
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lostFocus("app resigned active") }
        }
        log("input: \(request.owner) panel opened (previous app: \(previousApp?.bundleIdentifier ?? "none"))")
    }

    /// Cancels the open panel (if any).
    func cancel(reason: String = "cancelled") {
        guard let r = request else { return }
        log("input: \(r.owner) panel \(reason)")
        finish(commit: nil, reactivatePrevious: true)
    }

    /// Debug: commits `text` as if typed + Return (no synthetic keystrokes).
    func debugCommit(_ text: String) -> Bool {
        guard request != nil else { return false }
        field?.stringValue = text
        commit()
        return true
    }

    private func commit() {
        guard let r = request else { return }
        let text = field?.stringValue ?? ""
        log("input: \(r.owner) panel committed (len=\(text.count))")
        finish(commit: text, reactivatePrevious: true)
    }

    private func lostFocus(_ why: String) {
        guard request != nil else { return }
        cancel(reason: "cancelled (\(why))")
    }

    private func finish(commit text: String?, reactivatePrevious: Bool) {
        guard let r = request else { return }
        request = nil
        becameKey = false
        if let o = resignObserver { NotificationCenter.default.removeObserver(o) }
        resignObserver = nil
        field?.stringValue = ""   // don't keep typed text around
        panel?.orderOut(nil)
        if reactivatePrevious { handBackFocus() }
        // Callbacks last, so a callback that presents a new panel finds a clean state.
        if let text { r.onCommit(text) } else { r.onCancel() }
    }

    /// Gives activation back to the app that was frontmost before the panel opened.
    private func handBackFocus() {
        let prev = previousApp
        previousApp = nil
        guard NSApp.isActive else { return }   // the user already switched elsewhere
        if let prev, !prev.isTerminated {
            NSApp.yieldActivation(to: prev)
            prev.activate()
        } else {
            NSApp.hide(nil)   // deactivates; the system picks the next app
        }
    }

    // MARK: Panel

    private func makePanel() -> InputPanel {
        let width: CGFloat = 520, height: CGFloat = 64
        let p = InputPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                           styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView, .hudWindow, .utilityWindow],
                           backing: .buffered, defer: true)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.hidesOnDeactivate = false   // deactivation is handled (it cancels) rather than hiding silently
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = false
        p.worksWhenModal = true
        p.delegate = self
        p.onCancel = { [weak self] in self?.cancel(reason: "cancelled (Esc)") }

        let label = NSTextField(labelWithString: "")
        label.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        let f = NSTextField(string: "")
        f.font = NSFont.systemFont(ofSize: 17)
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.usesSingleLineMode = true
        f.cell?.wraps = false
        f.cell?.isScrollable = true
        f.lineBreakMode = .byClipping
        f.isAutomaticTextCompletionEnabled = false
        f.allowsCharacterPickerTouchBarItem = false
        f.delegate = self
        let stack = NSStackView(views: [label, f])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = p.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            f.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
        ])
        panel = p
        field = f
        promptLabel = label
        return p
    }

    /// Top centre of the screen under the mouse (the "active" screen for an accessory app).
    private func position(_ p: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { p.center(); return }
        let size = p.frame.size
        p.setFrameOrigin(NSPoint(x: vf.midX - size.width / 2, y: vf.maxY - size.height - vf.height * 0.18))
    }

    // MARK: Delegates

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commit()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancel(reason: "cancelled (Esc)")
            return true
        default:
            return false
        }
    }

    func windowDidBecomeKey(_ notification: Notification) { becameKey = true }

    func windowDidResignKey(_ notification: Notification) {
        guard becameKey else { return }
        lostFocus("lost focus")
    }
}

/// Borderless-looking HUD panel that can become key (and main is not needed).
private final class InputPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// Esc when the field editor did not take it.
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
