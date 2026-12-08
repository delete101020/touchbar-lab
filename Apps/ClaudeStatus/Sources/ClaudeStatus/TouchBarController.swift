import AppKit
import ClaudeStatusCore
import ClipboardCore
import FocusCore
import TouchBarKit

/// Control Strip indicator + system-modal expanded bar (sessions or permission prompt).
@MainActor
final class TouchBarController: NSObject {
    static let stripIdentifier = NSTouchBarItem.Identifier("dev.touchbarlab.ClaudeStatus.strip")
    static let mainIdentifier = NSTouchBarItem.Identifier("dev.touchbarlab.ClaudeStatus.main")

    /// Delay before Allow/Deny accept taps after (re)appearing.
    static let armDelay: TimeInterval = 0.4

    private let model: AppModel
    private let strip: ControlStripItem
    private let bar = NSTouchBar()
    private let mainItem = NSCustomTouchBarItem(identifier: TouchBarController.mainIdentifier)
    let availability = SystemTouchBar.availability

    private(set) var isPresented = false
    private var autoPresented = false
    /// Id of the permission currently on screen (re-arm buttons when it changes).
    private var shownPermissionId: String?
    private var shownQueued = 0
    private var allowButton: ArmedButton?
    private var denyButton: ArmedButton?

    /// Clipboard segment (nil if not set up).
    var clipboard: ClipboardController?
    /// Whole-bar clipboard mode. A permission request always pre-empts it (rebuild()).
    private(set) var clipboardMode = false
    /// Was the expanded bar up before clipboard mode was entered? (restore target)
    private var clipboardReturnPresented = false
    /// Short-lived message replacing the clipboard strip ("Copied — ⌘V to paste").
    private var clipboardMessage: String?
    private var clipboardMessageGeneration = 0
    /// Entry views currently on the bar, by slot ("r0", "p1") — debug tap/longpress.
    private var clipboardViews: [String: PressableItemView] = [:]
    /// Entry whose transform row is open (nil = the entry list).
    private var clipboardDetailId: UUID?

    /// Focus-sounds segment (nil if not set up).
    var focus: FocusController?
    /// Whole-bar focus mode. Mutually exclusive with clipboard mode; a permission
    /// request pre-empts it like everything else.
    private(set) var focusMode = false
    private var focusReturnPresented = false
    /// Views updated in place on each focus tick (no rebuild while the user drags).
    private weak var focusTimeLabel: NSTextField?
    private weak var focusDrain: DrainBar?
    private weak var focusIndicator: NSButton?
    private var lastStripText: NSAttributedString?

    init(model: AppModel) {
        self.model = model
        self.strip = ControlStripItem(identifier: TouchBarController.stripIdentifier, title: "○")
        super.init()
        bar.templateItems = [mainItem]
        bar.defaultItemIdentifiers = [TouchBarController.mainIdentifier]
        strip.onTap = { [weak self] in
            // The close box may have hidden clipboard mode silently; a strip tap means "sessions".
            self?.clipboardMode = false
            self?.focusMode = false
            self?.clipboardMessage = nil
            self?.clipboardDetailId = nil
            self?.show(auto: false)
        }
    }

    func install() {
        log("touchbar: private API availability:\n\(availability.report)")
        if !availability.isFullyAvailable {
            log("touchbar: WARNING some private Touch Bar APIs are missing; system-wide bar may not appear (menu bar item still works)")
        }
        // The system close box (left edge) closes the bar. We can't observe it, but
        // while the bar is up the Control Strip is collapsed, so a strip tap always
        // means "show" (see stripTapped) and a stale `isPresented` is harmless.
        SystemTouchBar.setShowsCloseBoxWhenFrontmost(true)
        let ok = strip.install()
        log("touchbar: control strip item install \(ok ? "ok" : "FAILED")")
        refresh()
    }

    func uninstall() {
        SystemTouchBar.dismiss(bar)
        strip.uninstall()
    }

    // MARK: Presentation

    /// Session list sits next to the collapsed Control Strip (~700 pt). A permission
    /// prompt covers the Control Strip too (placement 1, as MTMR/Pock do) so the
    /// summary and Allow/Deny fit on the 1085 pt bar.
    static let permissionPlacement: SystemTouchBar.Placement = .raw(1)
    private var presentedPlacement: SystemTouchBar.Placement?

    private var desiredPlacement: SystemTouchBar.Placement {
        // Clipboard mode uses the wide placement too (room for the entries).
        (model.store.permissions.isEmpty && !clipboardMode && !focusMode) ? .standard : Self.permissionPlacement
    }

    func show(auto: Bool) {
        if !isPresented { autoPresented = auto }
        rebuild()
        let placement = desiredPlacement
        // Re-presenting an already-presented bar does not change its placement;
        // minimize first so a switch to the wide placement takes effect.
        if isPresented, let current = presentedPlacement, current != placement {
            SystemTouchBar.minimize(bar)
        }
        if SystemTouchBar.present(bar, trayIdentifier: Self.stripIdentifier, placement: placement) {
            isPresented = true
            presentedPlacement = placement
            strip.reassertPresence()
            log("touchbar: expanded bar presented\(auto ? " (auto)" : "") placement=\(placement)")
        } else {
            log("touchbar: present FAILED (API unavailable)")
        }
    }

    func hide() {
        SystemTouchBar.minimize(bar)
        strip.reassertPresence()
        isPresented = false
        autoPresented = false
        presentedPlacement = nil
        log("touchbar: expanded bar minimized")
    }

    func permissionQueued(_ req: PermissionRequest) {
        show(auto: true)
    }

    /// Called on every model change.
    func refresh() {
        updateStrip()
        if model.store.permissions.isEmpty && shownPermissionId != nil {
            shownPermissionId = nil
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

    // MARK: Strip

    private func updateStrip() {
        let store = model.store
        let agg = store.aggregate
        let s = NSMutableAttributedString(string: Style.glyph(for: agg),
                                          attributes: [.foregroundColor: Style.color(for: agg),
                                                       .font: NSFont.systemFont(ofSize: 14, weight: .bold)])
        let count: Int
        switch agg {
        case .attention: count = store.count(.permission) + store.count(.waiting)
        case .working: count = store.count(.working)
        case .idle: count = store.sessions.count
        case .none: count = 0
        }
        // The Control Strip slot is fixed at ~55 pt (the system ignores a wider button), so
        // while the focus sign is shown the session count gives way to it; the glyph's
        // colour still carries the aggregate state, and the sessions bar has the details.
        let focusSign = focus?.userPlaying == true
        if count > 0 && !focusSign {
            s.append(NSAttributedString(string: " \(count)", attributes: [.foregroundColor: NSColor.white,
                                                                         .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)]))
        }
        // Focus sounds: a small note (green playing, grey paused/ducked) + minutes left.
        if let focus, focus.userPlaying {
            let color: NSColor = focus.state == .playing || focus.state == .dipping ? .systemGreen : .systemGray
            var t = "♪"
            // Whole minutes left, no unit (the slot fits ~3 characters after the glyph).
            if let r = focus.remaining { t += r < 60 ? "<1" : "\(Int((r / 60).rounded(.up)))" }
            s.append(NSAttributedString(string: t, attributes: [.foregroundColor: color,
                                                               .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)]))
        }
        // Avoid redundant updates (called on every focus tick).
        if let last = lastStripText, last.isEqual(to: s) { return }
        lastStripText = s.copy() as? NSAttributedString
        strip.setTitle(s)
    }

    // MARK: Expanded bar content

    private func rebuild() {
        if let req = model.store.permissions.first {
            let queued = model.store.permissions.count - 1
            // Only rebuild (and re-arm) when what the buttons act on changes, so
            // unrelated session events don't keep disabling Allow/Deny.
            if shownPermissionId == req.id && shownQueued == queued && allowButton != nil { return }
            mainItem.view = permissionView(req, queued: queued)
            shownPermissionId = req.id
            shownQueued = queued
            allowButton?.arm(after: Self.armDelay)
            denyButton?.arm(after: Self.armDelay)
        } else if clipboardMode, let clipboard {
            allowButton = nil
            denyButton = nil
            mainItem.view = clipboardView(clipboard)
        } else if focusMode, let focus {
            allowButton = nil
            denyButton = nil
            clipboardViews = [:]
            mainItem.view = focusView(focus)
        } else {
            allowButton = nil
            denyButton = nil
            clipboardViews = [:]
            mainItem.view = sessionsView()
        }
    }

    // MARK: Focus mode

    func enterFocusMode(via source: String) {
        guard focus != nil else { return }
        if !focusMode {
            focusReturnPresented = clipboardMode ? clipboardReturnPresented : isPresented
            clipboardMode = false
            clipboardDetailId = nil
            clipboardMessage = nil
            focusMode = true
        }
        autoPresented = false
        log("touchbar: focus mode ON via \(source)\(model.store.permissions.isEmpty ? "" : " (permission request pending: it stays in front)")")
        show(auto: false)
    }

    func exitFocusMode(via source: String) {
        guard focusMode else { return }
        focusMode = false
        log("touchbar: focus mode OFF via \(source) (restoring \(focusReturnPresented ? "sessions bar" : "collapsed strip"))")
        if focusReturnPresented || !model.store.permissions.isEmpty {
            show(auto: autoPresented)
        } else {
            rebuild()
            hide()
        }
    }

    /// Focus state changed (playing/ducked/…, sound, timer).
    func focusChanged() {
        updateStrip()
        if isPresented { rebuild() }   // the permission view ignores this (no re-arm)
    }

    /// ~4 Hz while focus audio is active: remaining time, drain bar, indicators.
    func focusTick() {
        updateStrip()
        guard let focus else { return }
        focusDrain?.progress = focus.progress ?? 0
        focusTimeLabel?.stringValue = focusStatusText(focus)
        focusIndicator?.title = focusIndicatorTitle(focus)
    }

    private func focusStatusText(_ f: FocusController) -> String {
        var parts: [String] = []
        if let r = f.remaining { parts.append(FocusTimer.format(r)) }
        switch f.state {
        case .stopped: parts.append("Stopped")
        case .pausedForMeeting: parts.append("Paused · meeting")
        case .ducked: parts.append("Ducked")
        case .playing, .dipping: if parts.isEmpty { parts.append("Playing") }
        }
        if f.silent { parts.append("silent") }
        return parts.joined(separator: " · ")
    }

    private func focusIndicatorTitle(_ f: FocusController) -> String {
        guard f.userPlaying else { return "" }
        return f.remaining.map { FocusTimer.compact($0) } ?? ""
    }

    private func focusColor(_ f: FocusController) -> NSColor {
        switch f.state {
        case .playing, .dipping: return .systemGreen
        case .ducked: return .systemOrange
        case .pausedForMeeting: return .systemYellow
        case .stopped: return .white
        }
    }

    private func focusView(_ f: FocusController) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY

        let back = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!,
                            target: self, action: #selector(focusBackTapped))
        back.bezelStyle = .rounded
        row.addArrangedSubview(back)

        let play = NSButton(image: coloredSymbol(f.userPlaying ? "stop.fill" : "play.fill",
                                                 color: f.userPlaying ? .systemRed : .systemGreen),
                            target: self, action: #selector(focusPlayTapped))
        play.bezelStyle = .rounded
        play.widthAnchor.constraint(equalToConstant: 56).isActive = true
        row.addArrangedSubview(play)

        let sounds = NSSegmentedControl(labels: NoiseKind.allCases.map(\.title), trackingMode: .selectOne,
                                        target: self, action: #selector(focusSoundChanged(_:)))
        sounds.selectedSegment = NoiseKind.allCases.firstIndex(of: f.prefs.sound) ?? 0
        row.addArrangedSubview(sounds)

        row.addArrangedSubview(symbol("speaker.wave.1.fill", color: .lightGray))
        let slider = TouchSlider(value: f.prefs.volume, width: 130)
        slider.tint = .systemGreen
        slider.onChange = { [weak self] v, final in self?.focus?.setVolume(v, final: final, via: "touchbar-slider") }
        row.addArrangedSubview(slider)

        let timers = NSSegmentedControl(labels: ["Off"] + FocusTimer.choices.map(String.init), trackingMode: .selectOne,
                                        target: self, action: #selector(focusTimerChanged(_:)))
        if let m = f.timer.minutes {
            timers.selectedSegment = FocusTimer.choices.firstIndex(where: { Double($0) == m }).map { $0 + 1 } ?? -1
        } else {
            timers.selectedSegment = 0
        }
        row.addArrangedSubview(timers)

        let drain = DrainBar(progress: f.progress ?? 0, width: 90, tint: focusColor(f))
        row.addArrangedSubview(drain)
        let label = NSTextField(labelWithString: focusStatusText(f))
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        label.textColor = focusColor(f)
        label.lineBreakMode = .byTruncatingTail
        row.addArrangedSubview(label)
        focusDrain = drain
        focusTimeLabel = label
        return row
    }

    private func coloredSymbol(_ name: String, color: NSColor) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(config)!
    }

    @objc private func focusBackTapped() { exitFocusMode(via: "back-button") }
    @objc private func focusPlayTapped() { focus?.toggle(via: "touchbar") }
    @objc private func focusButtonTapped() { enterFocusMode(via: "sessions-bar-button") }
    @objc private func focusSoundChanged(_ sender: NSSegmentedControl) {
        guard NoiseKind.allCases.indices.contains(sender.selectedSegment) else { return }
        focus?.setSound(NoiseKind.allCases[sender.selectedSegment], via: "touchbar")
    }
    @objc private func focusTimerChanged(_ sender: NSSegmentedControl) {
        let i = sender.selectedSegment
        focus?.setTimer(minutes: i <= 0 ? nil : Double(FocusTimer.choices[i - 1]), via: "touchbar")
    }

    // MARK: Clipboard mode

    func enterClipboardMode(via source: String) {
        guard clipboard != nil else { return }
        if !clipboardMode {
            clipboardReturnPresented = focusMode ? focusReturnPresented : isPresented
            focusMode = false
            clipboardMode = true
        }
        autoPresented = false   // explicitly requested: don't auto-hide when a permission resolves
        clipboardMessage = nil
        clipboardDetailId = nil
        clipboardMessageGeneration += 1   // cancel a pending flash/exit
        log("touchbar: clipboard mode ON via \(source)\(model.store.permissions.isEmpty ? "" : " (permission request pending: it stays in front)")")
        show(auto: false)
    }

    /// Leaves clipboard mode and returns the bar to where it was before.
    func exitClipboardMode(via source: String) {
        guard clipboardMode else { return }
        clipboardMode = false
        clipboardMessage = nil
        clipboardDetailId = nil
        clipboardMessageGeneration += 1   // cancel a pending flash/exit
        log("touchbar: clipboard mode OFF via \(source) (restoring \(clipboardReturnPresented ? "sessions bar" : "collapsed strip"))")
        if clipboardReturnPresented || !model.store.permissions.isEmpty {
            show(auto: autoPresented)
        } else {
            rebuild()
            hide()
        }
    }

    func toggleClipboardMode(via source: String) {
        if clipboardMode && isPresented { exitClipboardMode(via: source) } else { enterClipboardMode(via: source) }
    }

    /// Clipboard content changed.
    func clipboardChanged() {
        if let id = clipboardDetailId, clipboard?.history.entry(id: id) == nil { clipboardDetailId = nil }
        if isPresented && clipboardMode && model.store.permissions.isEmpty { rebuild() }
    }

    private func flashClipboardMessage(_ text: String, thenExit: Bool) {
        clipboardMessage = text
        clipboardMessageGeneration += 1
        let gen = clipboardMessageGeneration
        if isPresented { rebuild() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.clipboardMessageGeneration == gen else { return }
                self.clipboardMessage = nil
                if thenExit { self.exitClipboardMode(via: "after-copy") } else if self.isPresented { self.rebuild() }
            }
        }
    }

    func clipboardEntryTapped(_ id: UUID, via source: String) {
        guard let clipboard else { return }
        switch clipboard.tap(id: id) {
        case .pasted: exitClipboardMode(via: "after-paste")
        case .copiedOnly: flashClipboardMessage("Copied — ⌘V to paste", thenExit: true)
        case .failed: log("touchbar: clipboard tap on a vanished entry ignored")
        }
    }

    func clipboardEntryLongPressed(_ id: UUID, via source: String) {
        guard let clipboard else { return }
        switch clipboard.togglePin(id: id) {
        case .pinned, .unpinned: if isPresented { rebuild() }
        case .notPinnable: flashClipboardMessage("Images can't be pinned", thenExit: false)
        case .pinLimit: flashClipboardMessage("Pin limit reached", thenExit: false)
        case .notFound: break
        }
    }

    /// Opens (or closes, with nil) the transform row for an entry.
    func openClipboardDetail(_ id: UUID?, via source: String) {
        clipboardDetailId = id
        if let id, let c = clipboard {
            log("touchbar: transform row opened via \(source) (\(c.offers(for: id).count) transform(s))")
        }
        if isPresented { rebuild() }
    }

    func clipboardTransformTapped(_ id: UUID, transform: String, via source: String) {
        guard let clipboard else { return }
        switch clipboard.applyTransform(id: id, transform: transform) {
        case .pasted: exitClipboardMode(via: "after-paste")
        case .copiedOnly: flashClipboardMessage("Copied — ⌘V to paste", thenExit: true)
        case .failed: log("touchbar: transform \(transform) not applicable / entry gone; ignored")
        }
    }

    var clipboardDetailSlot: String? {
        guard let id = clipboardDetailId, let h = clipboard?.history else { return nil }
        if let i = h.recent.firstIndex(where: { $0.id == id }) { return "r\(i)" }
        if let i = h.pins.firstIndex(where: { $0.id == id }) { return "p\(i)" }
        return nil
    }

    /// Debug: open the transform row for `slot` (through the chevron if it is on the bar).
    func debugClipboardDetail(slot: String) -> Bool {
        guard let entry = clipboard?.history.entry(slot: slot), !(clipboard?.offers(for: entry.id).isEmpty ?? true) else { return false }
        if let view = clipboardViews[slot], isPresented, clipboardMode, clipboardDetailId == nil {
            view.simulateAccessoryTap()
        } else {
            openClipboardDetail(entry.id, via: "debug-clip")
        }
        return true
    }

    /// Debug: apply a transform to `slot` (through its button if that row is on the bar).
    func debugClipboardTransform(slot: String, transform: String) -> Bool {
        guard let entry = clipboard?.history.entry(slot: slot),
              clipboard?.offers(for: entry.id).contains(where: { $0.id == transform }) == true else { return false }
        if let view = clipboardViews["t:\(transform)"], isPresented, clipboardMode, clipboardDetailId == entry.id {
            view.simulateTap()
        } else {
            clipboardTransformTapped(entry.id, transform: transform, via: "debug-clip")
        }
        return true
    }

    /// Debug: act on the entry in `slot` through the same paths as a touch.
    func debugClipboardAction(slot: String, longPress: Bool) -> Bool {
        guard let entry = clipboard?.history.entry(slot: slot) else { return false }
        if let view = clipboardViews[slot], isPresented, clipboardMode {
            longPress ? view.simulateLongPress() : view.simulateTap()   // through the on-bar view
        } else if longPress {
            clipboardEntryLongPressed(entry.id, via: "debug-clip")
        } else {
            clipboardEntryTapped(entry.id, via: "debug-clip")
        }
        return true
    }

    func debugClearHistory() { clipboardClearTapped() }

    private func symbol(_ name: String, color: NSColor = .white) -> NSView {
        let iv = NSImageView()
        // Palette colour baked into the image: the Touch Bar ignores contentTintColor here.
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        iv.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        iv.contentTintColor = color
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.setContentHuggingPriority(.required, for: .horizontal)
        return iv
    }

    private func glyph(for entry: ClipEntry) -> NSView {
        switch entry.content {
        case .image(let img):
            let iv = NSImageView()
            iv.image = img.thumbnailPNG.flatMap { NSImage(data: $0) }
                ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.translatesAutoresizingMaskIntoConstraints = false
            iv.wantsLayer = true
            iv.layer?.cornerRadius = 3
            iv.layer?.masksToBounds = true
            NSLayoutConstraint.activate([iv.widthAnchor.constraint(equalToConstant: ClipboardController.thumbnailSize.width),
                                         iv.heightAnchor.constraint(equalToConstant: ClipboardController.thumbnailSize.height)])
            return iv
        case .text(_, let kind):
            switch kind {
            case .color(let c):
                let sw = NSView()
                sw.wantsLayer = true
                sw.layer?.backgroundColor = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a).cgColor
                sw.layer?.cornerRadius = 8
                sw.layer?.borderWidth = 1
                sw.layer?.borderColor = NSColor(white: 1, alpha: 0.6).cgColor
                sw.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([sw.widthAnchor.constraint(equalToConstant: 16),
                                             sw.heightAnchor.constraint(equalToConstant: 16)])
                return sw
            case .url: return symbol("link", color: .systemBlue)
            case .filePath: return symbol("doc", color: .systemTeal)
            case .json: return symbol("curlybraces", color: .systemPurple)
            case .shell: return symbol("terminal", color: .systemGreen)
            case .text, .image: return symbol("text.alignleft", color: .lightGray)
            }
        }
    }

    private func entryView(_ entry: ClipEntry, slot: String, pinned: Bool) -> PressableItemView {
        var views: [NSView] = [glyph(for: entry)]
        if case .text = entry.content {
            let l = NSTextField(labelWithString: entry.preview)
            l.font = NSFont.systemFont(ofSize: 13)
            l.textColor = .white
            l.lineBreakMode = .byTruncatingTail
            views.append(l)
        } else {
            let l = NSTextField(labelWithString: entry.preview)
            l.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            l.textColor = .lightGray
            views.append(l)
        }
        var accessory: NSView?
        let offers = clipboard?.offers(for: entry.id) ?? []
        if !offers.isEmpty {
            // Accent when the entry was recognised (JWT, timestamp, …); grey when only
            // the generic encoders apply.
            let recognised = offers.contains { !$0.isGeneric }
            accessory = symbol("chevron.right.2", color: recognised ? .systemCyan : NSColor(white: 0.55, alpha: 1))
        }
        let v = PressableItemView(views: views, accessory: accessory)
        if accessory != nil {
            let id = entry.id
            v.onAccessoryTap = { [weak self] in self?.openClipboardDetail(id, via: "touchbar-chevron") }
        }
        if pinned {
            v.backgroundColor = NSColor(calibratedRed: 0.30, green: 0.26, blue: 0.10, alpha: 1)
            v.borderColor = NSColor.systemYellow.withAlphaComponent(0.7)
        }
        let id = entry.id
        v.onTap = { [weak self] in self?.clipboardEntryTapped(id, via: "touchbar-tap") }
        v.onLongPress = { [weak self] in self?.clipboardEntryLongPressed(id, via: "touchbar-longpress") }
        clipboardViews[slot] = v
        return v
    }

    private func clipboardView(_ clipboard: ClipboardController) -> NSView {
        clipboardViews = [:]
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY

        let back = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!,
                            target: self, action: #selector(clipboardBackTapped))
        back.bezelStyle = .rounded
        row.addArrangedSubview(back)
        row.addArrangedSubview(symbol("list.clipboard", color: .systemYellow))

        if let msg = clipboardMessage {
            let l = NSTextField(labelWithString: msg)
            l.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
            l.textColor = .systemGreen
            row.addArrangedSubview(l)
            return row
        }

        if let id = clipboardDetailId, let entry = clipboard.history.entry(id: id) {
            addDetail(entry, offers: clipboard.offers(for: id), to: row)
            return row
        }

        let h = clipboard.history
        if h.recent.isEmpty {
            let l = NSTextField(labelWithString: h.pins.isEmpty ? "Clipboard history is empty — copy something" : "No recent copies")
            l.textColor = .secondaryLabelColor
            row.addArrangedSubview(l)
        } else {
            let views = h.recent.enumerated().map { entryView($1, slot: "r\($0)", pinned: false) }
            row.addArrangedSubview(ScrollingStrip.make(views, minWidth: 120, maxWidth: h.pins.isEmpty ? 760 : 520))
        }
        if !h.pins.isEmpty {
            let sep = NSBox()
            sep.boxType = .separator
            sep.translatesAutoresizingMaskIntoConstraints = false
            sep.heightAnchor.constraint(equalToConstant: 24).isActive = true
            row.addArrangedSubview(sep)
            row.addArrangedSubview(symbol("pin.fill", color: .systemYellow))
            let views = h.pins.enumerated().map { entryView($1, slot: "p\($0)", pinned: true) }
            row.addArrangedSubview(ScrollingStrip.make(views, minWidth: 100, maxWidth: 260))
        }
        let clear = NSButton(title: "Clear", target: self, action: #selector(clipboardClearTapped))
        clear.bezelStyle = .rounded
        clear.isEnabled = !h.recent.isEmpty
        row.addArrangedSubview(clear)
        return row
    }

    /// Transform row: entry preview, then one button per applicable transform.
    private func addDetail(_ entry: ClipEntry, offers: [TransformOffer], to row: NSStackView) {
        let preview = NSStackView(views: [glyph(for: entry), NSTextField(labelWithString: entry.preview)])
        preview.spacing = 5
        (preview.views.last as? NSTextField)?.textColor = .lightGray
        (preview.views.last as? NSTextField)?.font = NSFont.systemFont(ofSize: 13)
        row.addArrangedSubview(preview)
        row.addArrangedSubview(symbol("arrow.right", color: .systemCyan))
        let buttons = offers.map { offer -> NSView in
            let title = NSTextField(labelWithString: offer.title)
            title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            title.textColor = .white
            let result = NSTextField(labelWithString: ClipPreview.text(for: offer.result,
                                                                       kind: ClipClassifier.classify(offer.result), maxLength: 16))
            result.font = NSFont.systemFont(ofSize: 11)
            result.textColor = .lightGray
            let b = PressableItemView(views: [title, result])
            if !offer.isGeneric { b.borderColor = NSColor.systemCyan.withAlphaComponent(0.6) }
            let id = entry.id, tid = offer.id
            b.onTap = { [weak self] in self?.clipboardTransformTapped(id, transform: tid, via: "touchbar-tap") }
            clipboardViews["t:\(tid)"] = b
            return b
        }
        row.addArrangedSubview(ScrollingStrip.make(buttons, minWidth: 200, maxWidth: 700))
    }

    @objc private func clipboardBackTapped() {
        // In the transform row, back returns to the entry list; otherwise leaves clipboard mode.
        if clipboardDetailId != nil { openClipboardDetail(nil, via: "back-button") } else { exitClipboardMode(via: "back-button") }
    }
    @objc private func clipboardClearTapped() { clipboard?.clearHistory() }
    @objc private func clipboardButtonTapped() { enterClipboardMode(via: "sessions-bar-button") }

    private func badge(_ profile: Profile) -> NSView {
        let label = NSTextField(labelWithString: profile.label)
        label.font = Style.badgeFont
        label.textColor = .black
        label.alignment = .center
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = Style.color(for: profile).cgColor
        box.layer?.cornerRadius = 5
        box.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -5),
            label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            box.heightAnchor.constraint(equalToConstant: 22),
        ])
        return box
    }

    private func pill(_ session: Session, state: SessionState, showProfile: Bool) -> NSView {
        let title = NSMutableAttributedString()
        if showProfile {
            title.append(NSAttributedString(string: "▍", attributes: [.foregroundColor: Style.color(for: session.key.profile), .font: Style.pillFont]))
            title.append(NSAttributedString(string: "\(ToolSummary.truncate(session.key.profile.label, to: 9)) ", attributes: [.foregroundColor: Style.color(for: session.key.profile), .font: Style.badgeFont]))
        }
        title.append(NSAttributedString(string: "● ", attributes: [.foregroundColor: Style.color(for: state), .font: Style.pillFont]))
        title.append(NSAttributedString(string: ToolSummary.truncate(session.project, to: 18), attributes: [.foregroundColor: NSColor.white, .font: Style.pillFont]))
        var detail = " \(state.label)"
        if let t = session.contextTokens { detail += " · \(TranscriptTokens.format(t))" }
        title.append(NSAttributedString(string: detail, attributes: [.foregroundColor: NSColor.lightGray, .font: NSFont.systemFont(ofSize: 12)]))
        let b = NSButton(title: "", target: nil, action: nil)
        b.attributedTitle = title
        b.bezelStyle = .rounded
        b.bezelColor = NSColor(white: 0.22, alpha: 1)
        return b
    }

    private func sessionsView() -> NSView {
        let store = model.store
        let sessions = store.orderedSessions
        let profiles = Set(sessions.map(\.key.profile))
        // Show the profile on each pill when more than one profile is live or the only one isn't default.
        let showProfile = profiles.count > 1 || profiles.contains { !$0.isDefault }

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 6
        if clipboard != nil {
            let b = NSButton(image: NSImage(systemSymbolName: "list.clipboard", accessibilityDescription: "Clipboard history")!,
                             target: self, action: #selector(clipboardButtonTapped))
            b.bezelStyle = .rounded
            row.addArrangedSubview(b)
        }
        if let focus {
            // Focus sounds: green waveform (+ minutes left) while playing.
            let b = NSButton(title: focusIndicatorTitle(focus),
                             image: coloredSymbol("waveform", color: focus.userPlaying ? focusColor(focus) : .white),
                             target: self, action: #selector(focusButtonTapped))
            b.imagePosition = .imageLeading
            b.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            b.bezelStyle = .rounded
            row.addArrangedSubview(b)
            focusIndicator = b
        }
        if sessions.isEmpty {
            let l = NSTextField(labelWithString: "No Claude Code sessions")
            l.textColor = .secondaryLabelColor
            row.addArrangedSubview(l)
        } else {
            let pills = NSStackView()
            pills.orientation = .horizontal
            pills.spacing = 6
            for s in sessions {
                pills.addArrangedSubview(pill(s, state: store.state(of: s.key) ?? s.baseState, showProfile: showProfile))
            }
            let scroll = NSScrollView()
            scroll.hasHorizontalScroller = false
            scroll.hasVerticalScroller = false
            scroll.drawsBackground = false
            scroll.documentView = pills
            pills.translatesAutoresizingMaskIntoConstraints = false
            scroll.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                pills.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
                pills.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
                pills.bottomAnchor.constraint(equalTo: scroll.contentView.bottomAnchor),
                scroll.heightAnchor.constraint(equalToConstant: 30),
                scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            ])
            scroll.setContentHuggingPriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(scroll)
        }
        return row
    }

    private func permissionView(_ req: PermissionRequest, queued: Int) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 6
        row.alignment = .centerY

        row.addArrangedSubview(badge(req.key.profile))

        let head = NSTextField(labelWithString: "\(ToolSummary.truncate(req.project, to: 14)) · \(ToolSummary.truncate(req.toolName, to: 18))")
        head.font = NSFont.systemFont(ofSize: 13, weight: .bold)
        head.textColor = .systemOrange
        head.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        row.addArrangedSubview(head)

        let summary = NSTextField(labelWithString: req.summary.isEmpty ? "(no details)" : req.summary)
        summary.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        summary.textColor = .white
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summary.setContentHuggingPriority(.defaultLow, for: .horizontal)
        summary.widthAnchor.constraint(lessThanOrEqualToConstant: 460).isActive = true
        row.addArrangedSubview(summary)

        if queued > 0 {
            let more = NSTextField(labelWithString: "+\(queued)")
            more.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold)
            more.textColor = .systemYellow
            row.addArrangedSubview(more)
        }

        let later = NSButton(title: "Terminal", target: self, action: #selector(laterTapped))
        later.bezelStyle = .rounded
        row.addArrangedSubview(later)

        let deny = ArmedButton(title: "Deny", color: .systemRed)
        deny.onArmedTap = { [weak self] in self?.answerFront(.deny) }
        let allow = ArmedButton(title: "Allow", color: .systemGreen)
        allow.onArmedTap = { [weak self] in self?.answerFront(.allow) }
        deny.widthAnchor.constraint(equalToConstant: 72).isActive = true
        allow.widthAnchor.constraint(equalToConstant: 72).isActive = true
        deny.disarm()
        allow.disarm()
        row.addArrangedSubview(deny)
        row.addArrangedSubview(allow)
        denyButton = deny
        allowButton = allow
        return row
    }

    private func answerFront(_ decision: PermissionDecision) {
        guard let id = shownPermissionId, model.store.permissions.first?.id == id else {
            log("touchbar: tap ignored, shown request is no longer at the front")
            return
        }
        model.answer(id: id, decision, via: "touchbar-tap")
    }

    @objc private func laterTapped() {
        guard let id = shownPermissionId else { return }
        model.dismiss(id: id, via: "touchbar-terminal-button")
    }
}
