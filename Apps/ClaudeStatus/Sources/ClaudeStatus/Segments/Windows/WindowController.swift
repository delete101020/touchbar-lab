import AppKit
import ApplicationServices
import WindowCore

/// Moves the frontmost app's focused window through the public Accessibility API.
/// The geometry is in WindowCore; this file only reads and writes AX attributes.
///
/// Which app is "frontmost" when a Touch Bar button is tapped: ClaudeStatus runs with
/// `.accessory` activation policy and never activates itself. The system-modal Touch Bar,
/// Carbon hot keys and status-item menus all deliver their actions without making us the
/// active app, so `NSWorkspace.shared.frontmostApplication` is still the user's app. As a
/// guard against that assumption ever failing, our own pid is refused outright: this code
/// never moves one of our own windows.
@MainActor
final class WindowController {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case notTrusted, noFrontApp, ownProcess, noWindow, fullScreen, minimized, notMovable
        case nothingToRestore, noTarget, noScreens
        case ax(String)

        /// Short enough for the bar.
        var description: String {
            switch self {
            case .notTrusted: return "Accessibility not allowed"
            case .noFrontApp: return "No frontmost app"
            case .ownProcess: return "Not moving ClaudeStatus itself"
            case .noWindow: return "No focused window"
            case .fullScreen: return "Window is full screen"
            case .minimized: return "Window is minimized"
            case .notMovable: return "Window can't be moved"
            case .nothingToRestore: return "Nothing to restore"
            case .noTarget: return "Nothing to do"
            case .noScreens: return "No screens"
            case .ax(let s): return "Move failed (\(s))"
            }
        }
    }

    /// The last real action (status snapshot). No titles or app names: those are user content.
    struct ActionRecord: Encodable, Equatable {
        let action: String
        let ok: Bool
        let message: String
        let from: WinRect?
        let target: WinRect?
        /// What the window reported after the move (apps clamp to their own minimums).
        let actual: WinRect?
        let seq: Int
    }

    /// The last dry run (debug): what `action` would do, nothing moved.
    struct DryRunRecord: Encodable, Equatable {
        let action: String
        let ok: Bool
        let message: String
        /// The window frame used: the real focused window's, or the one given in the command.
        let window: WinRect?
        let windowSource: String
        let target: WinRect?
        let screenCount: Int
        let gapPoints: Int
        let seq: Int
    }

    var gapPoints = 0
    private(set) var lastAction: ActionRecord?
    private(set) var lastDryRun: DryRunRecord?
    private var history = FrameHistory<WindowKey>()
    private var seq = 0

    /// Never the prompting variant: the user grants Accessibility from the menu / Settings.
    var trusted: Bool { AXIsProcessTrusted() }
    var restorableCount: Int { history.count }

    static func screens() -> [ScreenInfo] {
        NSScreen.screens.map { ScreenInfo(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    func forgetHistory() { history.removeAll() }

    // MARK: Real moves

    /// Performs `action` on the focused window. Returns a short message for the bar.
    @discardableResult
    func perform(_ action: WindowAction, via source: String) -> Result<String, Failure> {
        seq += 1
        let result = performUnrecorded(action)
        switch result {
        case .success(let r):
            log("windows: \(action.rawValue) via \(source): \(r.from) -> \(r.target) (got \(r.actual.map(\.description) ?? "?"))")
            lastAction = ActionRecord(action: action.rawValue, ok: true, message: action.title, from: r.from,
                                      target: r.target, actual: r.actual, seq: seq)
            return .success(action.title)
        case .failure(let f):
            log("windows: \(action.rawValue) via \(source): \(f)")
            lastAction = ActionRecord(action: action.rawValue, ok: false, message: f.description, from: nil,
                                      target: nil, actual: nil, seq: seq)
            return .failure(f)
        }
    }

    private struct Moved { let from: WinRect; let target: WinRect; let actual: WinRect? }

    private func performUnrecorded(_ action: WindowAction) -> Result<Moved, Failure> {
        let win: AXUIElement
        switch focusedWindow() {
        case .success(let w): win = w
        case .failure(let f): return .failure(f)
        }
        if bool(win, "AXFullScreen") == true { return .failure(.fullScreen) }
        if bool(win, kAXMinimizedAttribute) == true { return .failure(.minimized) }
        guard settable(win, kAXPositionAttribute) else { return .failure(.notMovable) }
        guard let from = frame(of: win) else { return .failure(.noWindow) }
        let key = WindowKey(win)

        let target: CGRect
        if action == .restore {
            guard let prev = history.previous(key) else { return .failure(.nothingToRestore) }
            target = prev
        } else {
            let screens = Self.screens()
            guard !screens.isEmpty else { return .failure(.noScreens) }
            guard let t = WindowLayout.target(action, window: from, screens: screens, gap: CGFloat(gapPoints)) else {
                return .failure(.noTarget)
            }
            target = t
        }

        if let err = setFrame(win, target) { return .failure(.ax(err)) }
        // History only changes once the move went through.
        if action == .restore { _ = history.popPrevious(key) } else { history.recordMove(key, from: from, to: target) }
        return .success(Moved(from: WinRect(from), target: WinRect(target), actual: frame(of: win).map(WinRect.init)))
    }

    // MARK: Dry run (debug)

    /// What `action` would do, without moving anything. `window` overrides the focused
    /// window's frame (AX coordinates), so it also works without Accessibility.
    func dryRun(_ action: WindowAction, window override: CGRect?) -> DryRunRecord {
        seq += 1
        let screens = Self.screens()
        var window = override
        var source = override == nil ? "focused" : "argument"
        var key: WindowKey?
        var failure: Failure?
        if window == nil {
            switch focusedWindow() {
            case .success(let w):
                window = frame(of: w)
                key = WindowKey(w)
                if window == nil { failure = .noWindow }
            case .failure(let f):
                failure = f
                source = "none"
            }
        }
        var target: CGRect?
        if failure == nil, let w = window {
            if action == .restore {
                target = key.flatMap { history.previous($0) }
                if target == nil { failure = .nothingToRestore }
            } else {
                target = WindowLayout.target(action, window: w, screens: screens, gap: CGFloat(gapPoints))
                if target == nil { failure = screens.isEmpty ? .noScreens : .noTarget }
            }
        }
        let rec = DryRunRecord(action: action.rawValue, ok: failure == nil,
                               message: failure?.description ?? "dry run: nothing moved",
                               window: window.map(WinRect.init), windowSource: source,
                               target: target.map(WinRect.init), screenCount: screens.count,
                               gapPoints: gapPoints, seq: seq)
        lastDryRun = rec
        log("windows: dry-run \(action.rawValue) window=\(rec.window?.description ?? "-") (\(source)) -> \(rec.target?.description ?? rec.message)")
        return rec
    }

    // MARK: Accessibility

    private func focusedWindow() -> Result<AXUIElement, Failure> {
        guard trusted else { return .failure(.notTrusted) }
        guard let app = NSWorkspace.shared.frontmostApplication else { return .failure(.noFrontApp) }
        // The assumption above (the user's app stays frontmost) is checked here, every time.
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return .failure(.ownProcess) }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        // An unresponsive app must not hang the main thread (the default is ~6 s).
        AXUIElementSetMessagingTimeout(axApp, 1.0)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXUIElementGetTypeID() else { return .failure(.noWindow) }
        let win = v as! AXUIElement
        AXUIElementSetMessagingTimeout(win, 1.0)
        return .success(win)
    }

    /// The window's AX frame (top-left origin of the primary screen).
    private func frame(of win: AXUIElement) -> CGRect? {
        guard let p = axValue(win, kAXPositionAttribute, .cgPoint, CGPoint.zero),
              let s = axValue(win, kAXSizeAttribute, .cgSize, CGSize.zero) else { return nil }
        return CGRect(origin: p, size: s)
    }

    /// Position, size, then position again: an app clamps a size that would cross the
    /// screen edge at the old position, and some reposition after a resize.
    /// Returns an error description, or nil on success.
    private func setFrame(_ win: AXUIElement, _ r: CGRect) -> String? {
        var p = r.origin
        var s = r.size
        guard let pv = AXValueCreate(.cgPoint, &p), let sv = AXValueCreate(.cgSize, &s) else { return "AXValueCreate" }
        // Apps with "enhanced user interface" on (Chromium/Electron once any assistive tech
        // has asked) animate every AX move, which turns position/size/position into a slow
        // wobble. Turn it off for the move and put it back (as other window managers do).
        let app = appElement(of: win)
        let enhanced = app.flatMap { bool($0, "AXEnhancedUserInterface") } == true
        if enhanced, let app { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        defer {
            if enhanced, let app { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
        }
        let e1 = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, pv)
        let e2 = AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sv)
        let e3 = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, pv)
        if e1 != .success && e3 != .success { return "position \(e3.rawValue)" }
        if e2 != .success && !settable(win, kAXSizeAttribute) { return nil }   // fixed-size window: moved only
        if e2 != .success { return "size \(e2.rawValue)" }
        return nil
    }

    private func appElement(of win: AXUIElement) -> AXUIElement? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(win, &pid) == .success, pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        return AXUIElementCreateApplication(pid)
    }

    private func axValue(_ el: AXUIElement, _ attr: String) -> AXValue? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        return (v as! AXValue)
    }

    private func axValue(_ el: AXUIElement, _ attr: String, _ type: AXValueType, _ initial: CGPoint) -> CGPoint? {
        guard let v = axValue(el, attr) else { return nil }
        var out = initial
        return AXValueGetValue(v, type, &out) ? out : nil
    }

    private func axValue(_ el: AXUIElement, _ attr: String, _ type: AXValueType, _ initial: CGSize) -> CGSize? {
        guard let v = axValue(el, attr) else { return nil }
        var out = initial
        return AXValueGetValue(v, type, &out) ? out : nil
    }

    private func bool(_ el: AXUIElement, _ attr: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private func settable(_ el: AXUIElement, _ attr: String) -> Bool {
        var ok = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(el, attr as CFString, &ok) == .success && ok.boolValue
    }
}

/// A window as a dictionary key: AX elements for the same window compare equal with CFEqual
/// even when fetched twice.
struct WindowKey: Hashable {
    let element: AXUIElement
    init(_ element: AXUIElement) { self.element = element }
    static func == (a: WindowKey, b: WindowKey) -> Bool { CFEqual(a.element, b.element) }
    func hash(into h: inout Hasher) { h.combine(CFHash(element)) }
}
