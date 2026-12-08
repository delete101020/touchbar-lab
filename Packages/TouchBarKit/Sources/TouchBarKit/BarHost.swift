import AppKit
import BarConfig

/// Presents an `NSTouchBar` system-wide. `SystemBarPresenter` is the real one; tests inject a fake.
@MainActor
public protocol BarPresenting: AnyObject {
    func present(_ bar: NSTouchBar, trayIdentifier: NSTouchBarItem.Identifier, placement: SystemTouchBar.Placement) -> Bool
    func minimize(_ bar: NSTouchBar)
    func dismiss(_ bar: NSTouchBar)
    func setShowsCloseBoxWhenFrontmost(_ shows: Bool)
}

@MainActor
public final class SystemBarPresenter: BarPresenting {
    public init() {}
    public func present(_ bar: NSTouchBar, trayIdentifier: NSTouchBarItem.Identifier, placement: SystemTouchBar.Placement) -> Bool {
        SystemTouchBar.present(bar, trayIdentifier: trayIdentifier, placement: placement)
    }
    public func minimize(_ bar: NSTouchBar) { SystemTouchBar.minimize(bar) }
    public func dismiss(_ bar: NSTouchBar) { SystemTouchBar.dismiss(bar) }
    public func setShowsCloseBoxWhenFrontmost(_ shows: Bool) { SystemTouchBar.setShowsCloseBoxWhenFrontmost(shows) }
}

/// The Control Strip item. `ControlStripItem` is the real one; tests inject a fake.
@MainActor
public protocol StripPresenting: AnyObject {
    var onTap: (() -> Void)? { get set }
    @discardableResult func install() -> Bool
    @discardableResult func reassertPresence() -> Bool
    func uninstall()
    func setTitle(_ title: NSAttributedString)
}

extension ControlStripItem: StripPresenting {}

/// Registers a global hot key; returns the OSStatus and, on success, how to unregister it.
/// `BarHost.systemHotKeys` is the real one (Carbon); tests inject a fake.
public typealias HotKeyRegistrar = @MainActor (SegmentHotKey) -> (status: OSStatus, unregister: (@MainActor () -> Void)?)

/// Hosts a system-wide bar made of segments.
///
/// Owns: the Control Strip item and its indicator, presenting / collapsing the expanded
/// bar and its placement, the mode stack, precedence, flashes and their timers, global hot
/// keys, and debug routing. Precedence, highest first:
///
/// 1. the pre-emptor (if active) — always in front, whatever a segment does;
/// 2. the active segment mode (at most one; entering another replaces it);
/// 3. the home bar (launchers + the home segment's content).
///
/// The mode stack has two levels: the base (home bar presented, or bar collapsed) and at
/// most one segment mode above it. Leaving a mode returns to the base that was current when
/// the first mode was entered, even if modes were switched in between.
@MainActor
public final class BarHost: NSObject, SegmentHost {
    public static let flashSeconds: TimeInterval = 1.2

    public let stripIdentifier: NSTouchBarItem.Identifier
    public let availability: SystemTouchBar.Availability
    public private(set) var home: HomeSegment!
    /// Content that pre-empts everything (set by the app, never by a segment).
    public var preemptor: BarPreemptor?
    public private(set) var segments: [BarSegment] = []

    public private(set) var isPresented = false
    public private(set) var autoPresented = false
    public private(set) var presentedPlacement: SystemTouchBar.Placement?
    /// Id of the segment whose mode is active (nil = home / collapsed).
    public private(set) var activeModeId: String?
    /// Base of the mode stack: was the bar presented before the first mode was entered?
    public private(set) var returnPresented = false
    /// Transient message shown in a segment's mode view.
    public private(set) var flashText: String?
    private var flashOwner: String?
    private var flashGeneration = 0

    private let bar = NSTouchBar()
    private let mainItem: NSCustomTouchBarItem
    private let presenter: BarPresenting
    private let strip: StripPresenting
    private let scheduler: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void
    private let logger: (String) -> Void
    private let reservedIds: Set<String>
    private var lastStripText: NSAttributedString?
    private let hotKeyRegistrar: HotKeyRegistrar
    private var hotKeyUnregisters: [@MainActor () -> Void] = []
    /// "id:⌃⌥⌘V" per registered hot key, to skip re-registering when nothing changed.
    public private(set) var registeredHotKeys: [String] = []
    /// Segments the config turned off: no launcher, strip sign, menu, hot keys, debug or mode.
    public private(set) var disabledIds: Set<String> = []
    /// Segments whose `start()` ran (and `stop()` didn't since).
    private var startedIds: Set<String> = []
    private var segmentsStarted = false

    /// - Parameters:
    ///   - reservedIds: ids segments may not use (e.g. keys of the host's own status snapshot).
    ///   - scheduler: runs a block on the main actor after a delay (flash timers).
    public init(stripIdentifier: NSTouchBarItem.Identifier,
                mainIdentifier: NSTouchBarItem.Identifier,
                strip: StripPresenting,
                home: HomeSegment,
                presenter: BarPresenting = SystemBarPresenter(),
                availability: SystemTouchBar.Availability = SystemTouchBar.availability,
                reservedIds: Set<String> = [],
                scheduler: @escaping @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void = BarHost.mainQueueScheduler,
                hotKeys: @escaping HotKeyRegistrar = BarHost.systemHotKeys,
                log: @escaping (String) -> Void) {
        self.stripIdentifier = stripIdentifier
        self.mainItem = NSCustomTouchBarItem(identifier: mainIdentifier)
        self.strip = strip
        self.presenter = presenter
        self.availability = availability
        self.reservedIds = reservedIds
        self.scheduler = scheduler
        self.hotKeyRegistrar = hotKeys
        self.logger = log
        super.init()
        bar.templateItems = [mainItem]
        bar.defaultItemIdentifiers = [mainIdentifier]
        strip.onTap = { [weak self] in self?.stripTapped() }
        self.home = home
        // The home segment is the host's own: its id may be a reserved one.
        segments.append(home)
        home.attach(to: self)
    }

    public static func mainQueueScheduler(_ delay: TimeInterval, _ block: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { block() } }
    }

    public static func systemHotKeys(_ hk: SegmentHotKey) -> (status: OSStatus, unregister: (@MainActor () -> Void)?) {
        let g = GlobalHotKey(action: hk.action)
        let st = g.register(keyCode: hk.keyCode, modifiers: hk.modifiers)
        guard st == noErr else { g.unregister(); return (st, nil) }
        return (st, { g.unregister() })
    }

    // MARK: Registration and lifecycle

    /// Adds a segment (launchers appear in registration order). Returns false, and logs,
    /// if the id is malformed, reserved or already taken.
    @discardableResult
    public func register(_ segment: BarSegment) -> Bool {
        let id = segment.id
        let valid = !id.isEmpty && id.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        guard valid, !reservedIds.contains(id), self.segment(id: id) == nil else {
            log("segments: REFUSED to register '\(id)' (malformed, reserved or duplicate id)")
            return false
        }
        segments.append(segment)
        segment.attach(to: self)
        return true
    }

    public func segment(id: String) -> BarSegment? { segments.first { $0.id == id } }

    public func isEnabled(_ segment: BarSegment) -> Bool { !disabledIds.contains(segment.id) }

    /// Registered segments the config has not turned off (the home segment always is on).
    public var enabledSegments: [BarSegment] { segments.filter(isEnabled) }

    // MARK: Config

    /// Applies the `segments` section of the config: for every registered segment (not the
    /// home one) reads `<id>.enabled`, hands `<id>` to `configure`, then — if the segments
    /// are running — stops newly disabled ones (leaving their mode first), starts newly
    /// enabled ones, and re-registers hot keys if any changed. Call before `startSegments()`
    /// and again on every reload. Keys for ids that are not registered stay unread, so the
    /// caller's unknown-key pass reports them.
    public func applyConfig(_ section: ConfigSection) {
        var newlyDisabled: [BarSegment] = []
        var newlyEnabled: [BarSegment] = []
        for seg in segments where seg !== home {
            let sub = section.section(seg.id)
            let on = sub.bool("enabled", default: true)
            seg.configure(sub)
            if on && disabledIds.contains(seg.id) {
                disabledIds.remove(seg.id)
                newlyEnabled.append(seg)
            } else if !on && !disabledIds.contains(seg.id) {
                disabledIds.insert(seg.id)
                newlyDisabled.append(seg)
            }
        }
        for seg in newlyDisabled {
            log("\(seg.id): disabled by config")
            if activeModeId == seg.id { exitMode(seg, via: "config") }
            if startedIds.remove(seg.id) != nil { seg.stop() }
        }
        for seg in newlyEnabled {
            log("\(seg.id): enabled by config")
            if segmentsStarted && !startedIds.contains(seg.id) {
                seg.start()
                startedIds.insert(seg.id)
            }
        }
        if segmentsStarted { registerHotKeys(force: false) }
        refreshContent()
    }

    public func install() {
        log("touchbar: private API availability:\n\(availability.report)")
        if !availability.isFullyAvailable {
            log("touchbar: WARNING some private Touch Bar APIs are missing; system-wide bar may not appear (menu bar item still works)")
        }
        // The system close box (left edge) closes the bar. We can't observe it, but
        // while the bar is up the Control Strip is collapsed, so a strip tap always
        // means "show" (see stripTapped) and a stale `isPresented` is harmless.
        presenter.setShowsCloseBoxWhenFrontmost(true)
        let ok = strip.install()
        log("touchbar: control strip item install \(ok ? "ok" : "FAILED")")
        refresh()
    }

    /// Starts every enabled segment in registration order, then registers their hot keys.
    public func startSegments() {
        segmentsStarted = true
        for seg in enabledSegments where !startedIds.contains(seg.id) {
            seg.start()
            startedIds.insert(seg.id)
        }
        registerHotKeys(force: true)
    }

    public func stopSegments() {
        for seg in segments where startedIds.contains(seg.id) { seg.stop() }
        startedIds = []
        segmentsStarted = false
        unregisterHotKeys()
    }

    private func unregisterHotKeys() {
        for u in hotKeyUnregisters { u() }
        hotKeyUnregisters = []
        registeredHotKeys = []
    }

    /// (Re-)registers the hot keys of enabled segments; skipped when the set is unchanged.
    private func registerHotKeys(force: Bool) {
        let wanted = enabledSegments.flatMap { seg in seg.hotKeys.map { (seg, $0) } }
        let keys = wanted.map { "\($0.0.id):\($0.1.description)" }
        if !force && keys == registeredHotKeys { return }
        unregisterHotKeys()
        for (seg, hk) in wanted {
            let r = hotKeyRegistrar(hk)
            if r.status == noErr, let u = r.unregister {
                hotKeyUnregisters.append(u)
                registeredHotKeys.append("\(seg.id):\(hk.description)")
                log("\(seg.id): global hotkey \(hk.description) registered\(hk.note.map { " (\($0))" } ?? "")")
            } else {
                log("\(seg.id): global hotkey \(hk.description) NOT registered (OSStatus \(r.status); already taken?)")
            }
        }
    }

    public func uninstall() {
        presenter.dismiss(bar)
        strip.uninstall()
    }

    public func log(_ message: String) { logger(message) }

    // MARK: Presentation

    public var canPresent: Bool { availability.systemModal }
    private var preempted: Bool { preemptor?.isActive ?? false }
    private var activeSegment: BarSegment? { activeModeId.flatMap { segment(id: $0) } }

    var desiredPlacement: SystemTouchBar.Placement {
        if let p = preemptor, p.isActive { return p.placement }
        if let seg = activeSegment { return seg.modePlacement }
        return .standard
    }

    public func show(auto: Bool) {
        if !isPresented { autoPresented = auto }
        rebuild()
        let placement = desiredPlacement
        // Re-presenting an already-presented bar does not change its placement;
        // minimize first so a switch to the wide placement takes effect.
        if isPresented, let current = presentedPlacement, current != placement {
            presenter.minimize(bar)
        }
        if presenter.present(bar, trayIdentifier: stripIdentifier, placement: placement) {
            isPresented = true
            presentedPlacement = placement
            strip.reassertPresence()
            log("touchbar: expanded bar presented\(auto ? " (auto)" : "") placement=\(placement)")
        } else {
            log("touchbar: present FAILED (API unavailable)")
        }
    }

    public func hide() {
        presenter.minimize(bar)
        strip.reassertPresence()
        isPresented = false
        autoPresented = false
        presentedPlacement = nil
        log("touchbar: expanded bar minimized")
    }

    /// The pre-emptor became active (e.g. a permission request arrived): bring the bar up.
    public func preemptionArrived() {
        show(auto: true)
    }

    /// Call after every change of the app's state (and of the pre-emptor).
    public func refresh() {
        updateStrip()
        if let p = preemptor, !p.isActive, p.resolvedSinceShown() {
            if autoPresented {
                rebuild()
                hide()
                return
            }
        }
        if isPresented {
            if presentedPlacement != desiredPlacement {
                show(auto: autoPresented)   // re-present with the other placement
            } else {
                rebuild()
            }
        }
    }

    private func stripTapped() {
        // The close box may have hidden a mode silently; a strip tap means "home".
        if let seg = activeSegment {
            activeModeId = nil
            seg.modeDidEnd()
        }
        cancelFlash()
        show(auto: false)
    }

    // MARK: Strip

    private func updateStrip() {
        let extras = enabledSegments.compactMap { $0.stripIndicator() }
        let s = NSMutableAttributedString(attributedString: home.homeStripIndicator(compact: !extras.isEmpty))
        for e in extras { s.append(e) }
        // Avoid redundant updates (called on every tick of a segment).
        if let last = lastStripText, last.isEqual(to: s) { return }
        lastStripText = s.copy() as? NSAttributedString
        strip.setTitle(s)
    }

    // MARK: Content

    private func rebuild() {
        if let p = preemptor, p.isActive {
            p.render(into: mainItem)
            return
        }
        preemptor?.didYield()
        if let seg = activeSegment {
            if let v = seg.makeModeView(flash: flashOwner == seg.id ? flashText : nil) {
                mainItem.view = v
                return
            }
            // A segment that cannot draw its mode must not leave the bar empty.
            log("touchbar: \(seg.id) returned no mode view; back to the home bar")
            activeModeId = nil
            cancelFlash()
            seg.modeDidEnd()
        }
        mainItem.view = homeView()
    }

    private func homeView() -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 6
        for seg in enabledSegments {
            if let l = seg.makeLauncher() { row.addArrangedSubview(l) }
        }
        row.addArrangedSubview(home.makeHomeContent())
        return row
    }

    /// The view currently on the bar (tests and diagnostics).
    public var currentView: NSView? { mainItem.view }

    // MARK: Modes (SegmentHost)

    public func isModeActive(_ segment: BarSegment) -> Bool { activeModeId == segment.id }

    public func enterMode(_ segment: BarSegment, via source: String) {
        guard segment.hasMode, self.segment(id: segment.id) === segment else {
            log("touchbar: \(segment.id) has no mode (or is not registered); ignored")
            return
        }
        guard isEnabled(segment) else {
            log("touchbar: \(segment.id) is disabled by config; mode not entered")
            return
        }
        if activeModeId != segment.id {
            if let old = activeSegment {
                old.modeDidEnd()    // keep the base: switching modes does not stack
            } else {
                returnPresented = isPresented
            }
            activeModeId = segment.id
        }
        cancelFlash()
        segment.modeDidBegin()
        autoPresented = false   // explicitly requested: don't auto-hide when the pre-emptor resolves
        log("touchbar: \(segment.id) mode ON via \(source)\(preempted ? " (\(preemptor!.name) pending: it stays in front)" : "")")
        show(auto: false)
    }

    public func exitMode(_ segment: BarSegment, via source: String) {
        guard activeModeId == segment.id else { return }
        activeModeId = nil
        cancelFlash()
        segment.modeDidEnd()
        log("touchbar: \(segment.id) mode OFF via \(source) (restoring \(returnPresented ? "home bar" : "collapsed strip"))")
        if returnPresented || preempted {
            show(auto: autoPresented)
        } else {
            rebuild()
            hide()
        }
    }

    public func toggleMode(_ segment: BarSegment, via source: String) {
        if isModeActive(segment) && isPresented { exitMode(segment, via: source) } else { enterMode(segment, via: source) }
    }

    public func flash(_ text: String, in segment: BarSegment, thenExit: Bool) {
        flashText = text
        flashOwner = segment.id
        flashGeneration += 1
        let gen = flashGeneration
        if isPresented { rebuild() }
        scheduler(Self.flashSeconds) { [weak self, weak segment] in
            guard let self, self.flashGeneration == gen else { return }
            self.flashText = nil
            self.flashOwner = nil
            if thenExit, let segment { self.exitMode(segment, via: "after-flash") } else if self.isPresented { self.rebuild() }
        }
    }

    private func cancelFlash() {
        flashText = nil
        flashOwner = nil
        flashGeneration += 1
    }

    public func refreshContent() {
        updateStrip()
        if isPresented { rebuild() }
    }

    public func refreshMode(_ segment: BarSegment) {
        if isPresented && activeModeId == segment.id && !preempted { rebuild() }
    }

    public func refreshStrip() { updateStrip() }

    // MARK: Debug routing, snapshot, menu

    /// Routes a debug command to a segment. The caller must only call this when the app
    /// runs in debug mode. `show` / `hide` are handled here for segments with a mode.
    /// Never throws: an unknown id or a failing segment yields `.failure` and leaves the bar as it was.
    public func routeDebug(segment id: String, _ command: SegmentCommand) -> Result<Void, SegmentError> {
        guard let seg = segment(id: id) else {
            log("debug-segment: unknown segment '\(id)'; ignored")
            return .failure(.unknownSegment(id))
        }
        guard isEnabled(seg) else {
            log("debug-segment: segment '\(id)' is disabled by config; ignored")
            return .failure(.failed("segment '\(id)' is disabled by config"))
        }
        if seg.hasMode && (command.name == "show" || command.name == "hide") {
            if command.name == "show" { enterMode(seg, via: "debug-\(id)") } else { exitMode(seg, via: "debug-\(id)") }
            return .success(())
        }
        do {
            try seg.handleDebug(command)
            return .success(())
        } catch let e as SegmentError {
            log("debug-segment \(id) \(command.name): \(e)")
            return .failure(e)
        } catch {
            log("debug-segment \(id) \(command.name): \(error)")
            return .failure(.failed("\(error)"))
        }
    }

    /// Each segment's status slice, by id (segments without one are omitted).
    public func snapshots() -> [(id: String, value: any Encodable)] {
        enabledSegments.compactMap { seg in seg.snapshot(modeShown: isModeActive(seg)).map { (seg.id, $0) } }
    }

    /// Each segment's non-empty menu section, in registration order.
    public func menuSections() -> [[NSMenuItem]] {
        enabledSegments.map { $0.menuItems() }.filter { !$0.isEmpty }
    }
}
