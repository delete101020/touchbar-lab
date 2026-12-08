import AppKit
import BarConfig

/// One feature of a host app's system-wide bar (clipboard history, focus sounds, …).
///
/// A segment contributes UI and behaviour through this protocol only; the `BarHost` owns
/// presentation, the mode stack, precedence, flashes and the Control Strip item. A segment
/// never builds the whole bar itself, and has no access to the host's pre-empting content
/// (`BarPreemptor`): while that is active, nothing a segment returns is shown.
///
/// Everything except `id` has a default, so a segment implements only what it offers.
@MainActor
public protocol BarSegment: AnyObject {
    /// Stable, lowercase id (`[a-z0-9-]+`). Used for debug routing, as the key of the
    /// segment's slice of the status snapshot, and as the log prefix.
    var id: String { get }

    /// Placement of the segment's full-bar mode. Default: `.raw(1)` (covers the Control
    /// Strip, the full 1085 pt width).
    var modePlacement: SystemTouchBar.Placement { get }
    /// Whether the segment has a full-bar mode (`makeModeView`). Default: false.
    var hasMode: Bool { get }

    /// Called once by `BarHost.register`. Keep the host `weak`.
    func attach(to host: SegmentHost)
    /// The segment's slice of the user's config file (`segments.<id>`), read through the
    /// section's typed accessors (which clamp and report). Called before `start()` and again
    /// on every reload, so apply changes live. `enabled` is read by the host, not here; a
    /// changed hot key only needs `hotKeys` to return it (the host re-registers).
    func configure(_ config: ConfigSection)
    /// After the bar is installed (start watchers, timers…). Hot keys are registered right after.
    /// Also called when the config re-enables a disabled segment (after a `stop()`).
    func start()
    /// On quit, and when the config disables the segment (it may be started again later).
    func stop()

    /// Button on the home bar that opens the segment (nil = none). Called whenever the
    /// home bar is rebuilt; the segment may keep a weak reference to update it in place.
    func makeLauncher() -> NSView?
    /// The full-bar mode view, or nil if the segment has no mode. `flash` is the transient
    /// message the host is currently showing for this segment (see `SegmentHost.flash`).
    func makeModeView(flash: String?) -> NSView?
    /// The segment's mode became the active one (also called when it is re-entered).
    func modeDidBegin()
    /// The segment's mode ended (back button, another mode, the strip, after a flash…).
    func modeDidEnd()

    /// Appended to the Control Strip indicator (nil = nothing). Keep it to a few
    /// characters: the system fixes the slot at about 55 pt.
    func stripIndicator() -> NSAttributedString?

    /// The segment's section of the host's menu bar menu (rebuilt each time it opens).
    func menuItems() -> [NSMenuItem]

    /// Global hot keys, registered by the host after `start()`.
    var hotKeys: [SegmentHotKey] { get }

    /// A debug command (the host only routes these when the app runs with `--debug`).
    /// `show` / `hide` are handled by the host for every segment that has a mode.
    /// Throw to report failure; the bar is unaffected either way.
    func handleDebug(_ command: SegmentCommand) throws

    /// The segment's slice of the status snapshot (nil = none). Never put secrets or
    /// user content here unless the segment runs on fake test data.
    func snapshot(modeShown: Bool) -> (any Encodable)?
}

public extension BarSegment {
    var modePlacement: SystemTouchBar.Placement { .raw(1) }
    var hasMode: Bool { false }
    func attach(to host: SegmentHost) {}
    func configure(_ config: ConfigSection) {}
    func start() {}
    func stop() {}
    func makeLauncher() -> NSView? { nil }
    func makeModeView(flash: String?) -> NSView? { nil }
    func modeDidBegin() {}
    func modeDidEnd() {}
    func stripIndicator() -> NSAttributedString? { nil }
    func menuItems() -> [NSMenuItem] { [] }
    var hotKeys: [SegmentHotKey] { [] }
    func handleDebug(_ command: SegmentCommand) throws { throw SegmentError.unknownCommand(command.name) }
    func snapshot(modeShown: Bool) -> (any Encodable)? { nil }
}

/// The segment shown when no mode is active (the "home" bar). The host lays out the home
/// bar as: every segment's launcher, in registration order, then `makeHomeContent()`.
@MainActor
public protocol HomeSegment: BarSegment {
    func makeHomeContent() -> NSView
    /// The start of the Control Strip indicator. `compact` is true when other segments
    /// append their own indicators, so the slot has less room.
    func homeStripIndicator(compact: Bool) -> NSAttributedString
}

/// Content that pre-empts everything (in ClaudeStatus: a pending permission request).
/// Not a segment: only the app wires it into the host, and segments cannot reach it.
@MainActor
public protocol BarPreemptor: AnyObject {
    /// True while it must own the whole bar.
    var isActive: Bool { get }
    /// For log lines ("permission request").
    var name: String { get }
    var placement: SystemTouchBar.Placement { get }
    /// Called on every rebuild while active. Put a view on `item` when what is shown must
    /// change; leave it alone otherwise.
    func render(into item: NSCustomTouchBarItem)
    /// A rebuild while inactive is about to replace it on the bar.
    func didYield()
    /// True once (and resets) when what it last showed has been resolved since.
    func resolvedSinceShown() -> Bool
}

/// What the host offers a segment. Every bar-level change goes through here, so the host
/// can keep the mode stack, precedence and timers consistent.
@MainActor
public protocol SegmentHost: AnyObject {
    /// Whether the expanded bar is on screen (vs collapsed into the Control Strip).
    var isPresented: Bool { get }
    /// Whether system-wide presentation is available (for enabling menu items).
    var canPresent: Bool { get }
    func isModeActive(_ segment: BarSegment) -> Bool
    /// Make the segment's mode the active one and show the bar (wide placement).
    func enterMode(_ segment: BarSegment, via source: String)
    /// Leave the segment's mode; the bar returns to where it was before any mode.
    func exitMode(_ segment: BarSegment, via source: String)
    /// Exit if the segment's mode is on screen, otherwise enter it.
    func toggleMode(_ segment: BarSegment, via source: String)
    /// Show `text` in the segment's mode view for `BarHost.flashSeconds`, then clear it
    /// (and leave the mode if `thenExit`). Cancelled by any mode change.
    func flash(_ text: String, in segment: BarSegment, thenExit: Bool)
    /// Something the segment shows changed: update the strip, and rebuild the bar if it is up.
    func refreshContent()
    /// Rebuild only if the segment's mode is on screen and nothing pre-empts it.
    func refreshMode(_ segment: BarSegment)
    /// Only the Control Strip indicator changed (cheap; de-duplicated).
    func refreshStrip()
    func log(_ message: String)
}

/// A debug command routed to one segment.
public struct SegmentCommand: Sendable, Equatable {
    /// What to do ("tap", "timer", …).
    public var name: String
    /// What to do it to (a slot, an item id…), if anything.
    public var target: String?
    /// Free-form argument.
    public var text: String?
    /// Further named arguments.
    public var args: [String: String]

    public init(name: String, target: String? = nil, text: String? = nil, args: [String: String] = [:]) {
        self.name = name
        self.target = target
        self.text = text
        self.args = args
    }
}

public enum SegmentError: Error, Equatable, CustomStringConvertible {
    case unknownSegment(String)
    case unknownCommand(String)
    case invalidArgument(String)
    case failed(String)

    public var description: String {
        switch self {
        case .unknownSegment(let s): return "unknown segment '\(s)'"
        case .unknownCommand(let s): return "unknown command '\(s)'"
        case .invalidArgument(let s): return "invalid argument: \(s)"
        case .failed(let s): return s
        }
    }
}

/// A global hot key a segment wants. `note` is appended to the "registered" log line.
public struct SegmentHotKey {
    public let keyCode: UInt32
    public let modifiers: UInt32
    public let description: String
    public let note: String?
    public let action: @MainActor () -> Void

    public init(keyCode: UInt32, modifiers: UInt32, description: String, note: String? = nil,
                action: @escaping @MainActor () -> Void) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.description = description
        self.note = note
        self.action = action
    }

    /// From a config value (`ConfigSection.hotKey`).
    public init(_ spec: HotKeySpec, note: String? = nil, action: @escaping @MainActor () -> Void) {
        self.init(keyCode: spec.keyCode, modifiers: spec.modifiers, description: spec.description, note: note, action: action)
    }
}

/// A menu item that runs a closure (segments build menu sections without selectors).
@MainActor
public final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    public init(title: String, state: NSControl.StateValue = .off, enabled: Bool = true,
                handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        self.state = state
        isEnabled = enabled
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

public extension NSMenuItem {
    /// A disabled, informational menu item.
    static func label(_ title: String) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        mi.isEnabled = false
        return mi
    }

    /// A submenu holder.
    static func submenu(_ title: String, items: [NSMenuItem]) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let m = NSMenu()
        for i in items { m.addItem(i) }
        mi.submenu = m
        return mi
    }
}
