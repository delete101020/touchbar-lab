import AppKit
import BarConfig
import TouchBarKit
import WindowCore

/// Window snapping for the frontmost app's focused window: halves, quarters, maximize,
/// centre, next display, restore. Icon-only launcher; the mode holds the buttons. Moves
/// go through WindowController (Accessibility); the geometry is WindowCore.
@MainActor
final class WindowsSegment: NSObject, BarSegment {
    let id = "windows"
    var hasMode: Bool { true }

    let windows = WindowController()
    private(set) var settings = WindowSettings()
    private weak var host: SegmentHost?
    private var screenObserver: NSObjectProtocol?

    static func make(_ env: SegmentEnvironment) -> WindowsSegment { WindowsSegment() }

    func attach(to host: SegmentHost) { self.host = host }

    func configure(_ config: ConfigSection) {
        let s = WindowSettings.read(config)
        if s != settings { log("windows: gap \(s.gapPoints) pt, hotkey \(s.hotKey?.description ?? "none")") }
        settings = s
        windows.gapPoints = s.gapPoints
    }

    func start() {
        guard screenObserver == nil else { return }
        // "Next display" appears / disappears with the second screen.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.host?.refreshMode(self)
            }
        }
    }

    func stop() {
        if let o = screenObserver { NotificationCenter.default.removeObserver(o) }
        screenObserver = nil
        windows.forgetHistory()
    }

    var hotKeys: [SegmentHotKey] {
        guard let spec = settings.hotKey else { return [] }
        return [SegmentHotKey(spec, note: "toggles the windows bar") { [weak self] in
            guard let self else { return }
            self.host?.toggleMode(self, via: "hotkey")
        }]
    }

    // MARK: Views

    private static func symbol(_ names: [String], color: NSColor) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        for n in names {
            if let img = NSImage(systemSymbolName: n, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                return img
            }
        }
        return NSImage(size: NSSize(width: 15, height: 15))
    }

    private static func symbols(for action: WindowAction) -> [String] {
        switch action {
        case .leftHalf: return ["rectangle.lefthalf.filled", "rectangle.split.2x1"]
        case .rightHalf: return ["rectangle.righthalf.filled", "rectangle.split.2x1"]
        case .maximize: return ["rectangle.fill", "macwindow"]
        case .center: return ["rectangle.center.inset.filled", "square.center"]
        case .topLeft: return ["rectangle.inset.topleft.filled", "square.grid.2x2"]
        case .topRight: return ["rectangle.inset.topright.filled", "square.grid.2x2"]
        case .bottomLeft: return ["rectangle.inset.bottomleft.filled", "square.grid.2x2"]
        case .bottomRight: return ["rectangle.inset.bottomright.filled", "square.grid.2x2"]
        case .nextDisplay: return ["display.2", "rectangle.on.rectangle"]
        case .restore: return ["arrow.uturn.backward", "arrow.counterclockwise"]
        }
    }

    /// Icon only: the home bar is shared by every segment's launcher and the session pills.
    /// Orange while Accessibility is missing (the mode explains why).
    func makeLauncher() -> NSView? {
        let b = NSButton(image: Self.symbol(["rectangle.split.2x1", "macwindow"],
                                            color: windows.trusted ? .white : .systemOrange),
                         target: self, action: #selector(launcherTapped))
        b.bezelStyle = .rounded
        b.widthAnchor.constraint(equalToConstant: 44).isActive = true
        return b
    }

    /// Buttons in bar order (what the mode shows, and the snapshot reports).
    var offeredActions: [WindowAction] { WindowAction.offered(screenCount: NSScreen.screens.count) }

    func makeModeView(flash: String?) -> NSView? {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 6
        row.alignment = .centerY

        let back = NSButton(image: Self.symbol(["chevron.left"], color: .white), target: self, action: #selector(backTapped))
        back.bezelStyle = .rounded
        row.addArrangedSubview(back)

        guard windows.trusted else {
            // Do nothing to windows; say what is missing. Never call the prompting variant.
            let hint = NSTextField(labelWithString: flash ?? "Window snapping needs Accessibility: menu bar ▸ ClaudeStatus ▸ Open Accessibility Settings")
            hint.textColor = .systemOrange
            hint.lineBreakMode = .byTruncatingTail
            row.addArrangedSubview(hint)
            return row
        }

        for action in offeredActions {
            let b = NSButton(image: Self.symbol(Self.symbols(for: action), color: action == .restore ? .systemYellow : .white),
                             target: self, action: #selector(actionTapped(_:)))
            b.bezelStyle = .rounded
            b.tag = WindowAction.allCases.firstIndex(of: action) ?? 0
            b.toolTip = action.title
            b.widthAnchor.constraint(equalToConstant: 52).isActive = true
            if action == .restore && windows.restorableCount == 0 { b.isEnabled = false }
            row.addArrangedSubview(b)
            if action == .center || action == .bottomRight { row.setCustomSpacing(14, after: b) }   // groups: halves·max·centre | quarters | display·restore
        }

        let label = NSTextField(labelWithString: flash ?? lastText)
        label.textColor = flash == nil ? .lightGray : (windows.lastAction?.ok == false ? .systemOrange : .systemGreen)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(label)
        return row
    }

    private var lastText: String {
        guard let a = windows.lastAction else { return "Focused window" }
        return a.ok ? "Last: \(a.message)" : a.message
    }

    @objc private func launcherTapped() { host?.enterMode(self, via: "launcher") }
    @objc private func backTapped() { host?.exitMode(self, via: "back-button") }
    @objc private func actionTapped(_ sender: NSButton) {
        guard WindowAction.allCases.indices.contains(sender.tag) else { return }
        run(WindowAction.allCases[sender.tag], via: "touchbar")
    }

    private func run(_ action: WindowAction, via source: String) {
        let text: String
        switch windows.perform(action, via: source) {
        case .success(let t): text = t
        case .failure(let f): text = f.description
        }
        if host?.isModeActive(self) == true { host?.flash(text, in: self, thenExit: false) }
    }

    // MARK: Menu

    func menuItems() -> [NSMenuItem] {
        guard windows.trusted else {
            return [
                .label("Windows — needs Accessibility to move windows"),
                .label("   Turn ClaudeStatus on in System Settings › Privacy & Security › Accessibility"),
                ClosureMenuItem(title: "Open Accessibility Settings…") {
                    // Opens the pane only; does not trigger the system prompt.
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                },
            ]
        }
        let hk = settings.hotKey.map { "  (\($0.description))" } ?? ""
        return [
            .label("Windows — snap the focused window"),
            ClosureMenuItem(title: "Windows on Touch Bar\(hk)", enabled: host?.canPresent ?? false) { [weak self] in
                guard let self else { return }
                self.host?.enterMode(self, via: "menu")
            },
        ]
    }

    // MARK: Debug (--debug only; routed by the host)

    /// `dry-run <action> [--arg frame=x,y,w,h]`: computes the target (AX coordinates) and
    /// puts it in the snapshot as `lastDryRun`; nothing moves. Without `frame`, the focused
    /// window's frame is read (needs Accessibility).
    /// `move <action>`: really moves the focused window (as a tap would).
    func handleDebug(_ command: SegmentCommand) throws {
        func action() throws -> WindowAction {
            guard let a = (command.text ?? command.target).flatMap(WindowAction.init(rawValue:)) else {
                throw SegmentError.invalidArgument("\(command.name) \(command.text ?? "nil") (one of \(WindowAction.allCases.map(\.rawValue).joined(separator: ", ")))")
            }
            return a
        }
        switch command.name {
        case "dry-run":
            let a = try action()
            var frame: CGRect?
            if let f = command.args["frame"] {
                guard let r = WinRect.parse(f) else { throw SegmentError.invalidArgument("frame \(f) (expected x,y,w,h)") }
                frame = r.cgRect
            }
            let rec = windows.dryRun(a, window: frame)
            if !rec.ok { throw SegmentError.failed("dry-run \(a.rawValue): \(rec.message)") }
        case "move":
            let a = try action()
            if case .failure(let f) = windows.perform(a, via: "debug-windows") {
                throw SegmentError.failed("move \(a.rawValue): \(f)")
            }
            host?.refreshMode(self)
        default:
            throw SegmentError.unknownCommand(command.name)
        }
    }

    struct Snapshot: Encodable {
        let modeShown: Bool
        let trusted: Bool
        let screenCount: Int
        let gapPoints: Int
        let hotkey: String?
        let actions: [String]
        let restorable: Int
        let lastAction: WindowController.ActionRecord?
        let lastDryRun: WindowController.DryRunRecord?
    }

    func snapshot(modeShown: Bool) -> (any Encodable)? {
        let trusted = windows.trusted
        return Snapshot(modeShown: modeShown, trusted: trusted, screenCount: NSScreen.screens.count,
                        gapPoints: settings.gapPoints, hotkey: settings.hotKey?.description,
                        actions: trusted ? offeredActions.map(\.rawValue) : [],
                        restorable: windows.restorableCount,
                        lastAction: windows.lastAction, lastDryRun: windows.lastDryRun)
    }
}
