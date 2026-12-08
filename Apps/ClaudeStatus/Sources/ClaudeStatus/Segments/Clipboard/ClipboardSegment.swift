import AppKit
import BarConfig
import ClaudeStatusCore
import ClipboardCore
import TouchBarKit

/// The clipboard-history segment: launcher, clipboard mode (entries, pins, transform row),
/// menu section, ⌃⌥⌘V, debug commands and status slice. Logic lives in ClipboardController.
/// PRIVACY: never log clipboard contents — kind and length only.
@MainActor
final class ClipboardSegment: NSObject, BarSegment {
    let id = "clipboard"
    var hasMode: Bool { true }

    let clipboard: ClipboardController
    private weak var host: SegmentHost?
    /// Entry whose transform row is open (nil = the entry list).
    private var detailId: UUID?
    /// Entry views currently on the bar, by slot ("r0", "p1", "t:<transform>") — debug tap/longpress.
    private var views: [String: PressableItemView] = [:]

    /// `--debug-pasteboard` (requires `--debug`): watch a private, uniquely named pasteboard
    /// and never synthesize Cmd+V. For tests with fake content.
    static func make(_ env: SegmentEnvironment) -> ClipboardSegment {
        let wants = env.flag("--debug-pasteboard")
        if wants && !env.debug {
            log("--debug-pasteboard ignored: it requires --debug (watching the general pasteboard)")
        }
        let isPrivate = wants && env.debug
        let pb = isPrivate
            ? NSPasteboard(name: NSPasteboard.Name("dev.touchbarlab.ClaudeStatus.debug.\(UUID().uuidString)"))
            : NSPasteboard.general
        return ClipboardSegment(ClipboardController(pasteboard: pb, isPrivate: isPrivate))
    }

    init(_ clipboard: ClipboardController) {
        self.clipboard = clipboard
        super.init()
        clipboard.onChange = { [weak self] in self?.clipboardChanged() }
    }

    func attach(to host: SegmentHost) { self.host = host }
    func configure(_ config: ConfigSection) { clipboard.apply(ClipboardSettings.read(config)) }
    func start() { clipboard.start() }
    func stop() { clipboard.stop() }

    var hotKeys: [SegmentHotKey] {
        guard let spec = clipboard.settings.hotKey else { return [] }
        return [SegmentHotKey(spec) { [weak self] in
            guard let self else { return }
            self.host?.toggleMode(self, via: "hotkey")
        }]
    }

    func modeDidBegin() { detailId = nil }
    func modeDidEnd() {
        detailId = nil
        views = [:]   // off the bar: debug taps go through the model paths
    }

    /// Clipboard content changed.
    private func clipboardChanged() {
        if let id = detailId, clipboard.history.entry(id: id) == nil { detailId = nil }
        host?.refreshMode(self)
    }

    // MARK: Actions

    func entryTapped(_ id: UUID, via source: String) {
        switch clipboard.tap(id: id) {
        case .pasted: host?.exitMode(self, via: "after-paste")
        case .copiedOnly: host?.flash("Copied — ⌘V to paste", in: self, thenExit: true)
        case .failed: log("touchbar: clipboard tap on a vanished entry ignored")
        }
    }

    func entryLongPressed(_ id: UUID, via source: String) {
        switch clipboard.togglePin(id: id) {
        case .pinned, .unpinned: host?.refreshContent()
        case .notPinnable: host?.flash("Images can't be pinned", in: self, thenExit: false)
        case .pinLimit: host?.flash("Pin limit reached", in: self, thenExit: false)
        case .notFound: break
        }
    }

    /// Opens (or closes, with nil) the transform row for an entry.
    func openDetail(_ id: UUID?, via source: String) {
        detailId = id
        if let id {
            log("touchbar: transform row opened via \(source) (\(clipboard.offers(for: id).count) transform(s))")
        }
        host?.refreshContent()
    }

    func transformTapped(_ id: UUID, transform: String, via source: String) {
        switch clipboard.applyTransform(id: id, transform: transform) {
        case .pasted: host?.exitMode(self, via: "after-paste")
        case .copiedOnly: host?.flash("Copied — ⌘V to paste", in: self, thenExit: true)
        case .failed: log("touchbar: transform \(transform) not applicable / entry gone; ignored")
        }
    }

    var detailSlot: String? {
        guard let id = detailId else { return nil }
        let h = clipboard.history
        if let i = h.recent.firstIndex(where: { $0.id == id }) { return "r\(i)" }
        if let i = h.pins.firstIndex(where: { $0.id == id }) { return "p\(i)" }
        return nil
    }

    private var modeOnScreen: Bool { (host?.isPresented ?? false) && (host?.isModeActive(self) ?? false) }

    @objc private func backTapped() {
        // In the transform row, back returns to the entry list; otherwise leaves clipboard mode.
        if detailId != nil { openDetail(nil, via: "back-button") } else { host?.exitMode(self, via: "back-button") }
    }
    @objc private func clearTapped() { clipboard.clearHistory() }
    @objc private func launcherTapped() { host?.enterMode(self, via: "sessions-bar-button") }

    // MARK: Views

    func makeLauncher() -> NSView? {
        let b = NSButton(image: NSImage(systemSymbolName: "list.clipboard", accessibilityDescription: "Clipboard history")!,
                         target: self, action: #selector(launcherTapped))
        b.bezelStyle = .rounded
        return b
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
            case .url: return BarSymbol.view("link", color: .systemBlue)
            case .filePath: return BarSymbol.view("doc", color: .systemTeal)
            case .json: return BarSymbol.view("curlybraces", color: .systemPurple)
            case .shell: return BarSymbol.view("terminal", color: .systemGreen)
            case .text, .image: return BarSymbol.view("text.alignleft", color: .lightGray)
            }
        }
    }

    private func entryView(_ entry: ClipEntry, slot: String, pinned: Bool) -> PressableItemView {
        var parts: [NSView] = [glyph(for: entry)]
        if case .text = entry.content {
            let l = NSTextField(labelWithString: entry.preview)
            l.font = NSFont.systemFont(ofSize: 13)
            l.textColor = .white
            l.lineBreakMode = .byTruncatingTail
            parts.append(l)
        } else {
            let l = NSTextField(labelWithString: entry.preview)
            l.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            l.textColor = .lightGray
            parts.append(l)
        }
        var accessory: NSView?
        let offers = clipboard.offers(for: entry.id)
        if !offers.isEmpty {
            // Accent when the entry was recognised (JWT, timestamp, …); grey when only
            // the generic encoders apply.
            let recognised = offers.contains { !$0.isGeneric }
            accessory = BarSymbol.view("chevron.right.2", color: recognised ? .systemCyan : NSColor(white: 0.55, alpha: 1))
        }
        let v = PressableItemView(views: parts, accessory: accessory)
        if accessory != nil {
            let id = entry.id
            v.onAccessoryTap = { [weak self] in self?.openDetail(id, via: "touchbar-chevron") }
        }
        if pinned {
            v.backgroundColor = NSColor(calibratedRed: 0.30, green: 0.26, blue: 0.10, alpha: 1)
            v.borderColor = NSColor.systemYellow.withAlphaComponent(0.7)
        }
        let id = entry.id
        v.onTap = { [weak self] in self?.entryTapped(id, via: "touchbar-tap") }
        v.onLongPress = { [weak self] in self?.entryLongPressed(id, via: "touchbar-longpress") }
        views[slot] = v
        return v
    }

    func makeModeView(flash: String?) -> NSView? {
        views = [:]
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY

        let back = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!,
                            target: self, action: #selector(backTapped))
        back.bezelStyle = .rounded
        row.addArrangedSubview(back)
        row.addArrangedSubview(BarSymbol.view("list.clipboard", color: .systemYellow))

        if let msg = flash {
            let l = NSTextField(labelWithString: msg)
            l.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
            l.textColor = .systemGreen
            row.addArrangedSubview(l)
            return row
        }

        if let id = detailId, let entry = clipboard.history.entry(id: id) {
            addDetail(entry, offers: clipboard.offers(for: id), to: row)
            return row
        }

        let h = clipboard.history
        if h.recent.isEmpty {
            let l = NSTextField(labelWithString: h.pins.isEmpty ? "Clipboard history is empty — copy something" : "No recent copies")
            l.textColor = .secondaryLabelColor
            row.addArrangedSubview(l)
        } else {
            let entries = h.recent.enumerated().map { entryView($1, slot: "r\($0)", pinned: false) }
            row.addArrangedSubview(ScrollingStrip.make(entries, minWidth: 120, maxWidth: h.pins.isEmpty ? 760 : 520))
        }
        if !h.pins.isEmpty {
            let sep = NSBox()
            sep.boxType = .separator
            sep.translatesAutoresizingMaskIntoConstraints = false
            sep.heightAnchor.constraint(equalToConstant: 24).isActive = true
            row.addArrangedSubview(sep)
            row.addArrangedSubview(BarSymbol.view("pin.fill", color: .systemYellow))
            let entries = h.pins.enumerated().map { entryView($1, slot: "p\($0)", pinned: true) }
            row.addArrangedSubview(ScrollingStrip.make(entries, minWidth: 100, maxWidth: 260))
        }
        let clear = NSButton(title: "Clear", target: self, action: #selector(clearTapped))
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
        row.addArrangedSubview(BarSymbol.view("arrow.right", color: .systemCyan))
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
            b.onTap = { [weak self] in self?.transformTapped(id, transform: tid, via: "touchbar-tap") }
            views["t:\(tid)"] = b
            return b
        }
        row.addArrangedSubview(ScrollingStrip.make(buttons, minWidth: 200, maxWidth: 700))
    }

    // MARK: Menu

    func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        items.append(ClosureMenuItem(title: "Clipboard History\(clipboard.settings.hotKey.map { "  (\($0.description))" } ?? "")",
                                     enabled: host?.canPresent ?? false) { [weak self] in
            guard let self else { return }
            self.host?.toggleMode(self, via: "menu")
        })
        if clipboard.isPrivate { items.append(.label("Clipboard: watching PRIVATE debug pasteboard")) }
        if clipboard.accessibilityTrusted {
            items.append(.label("Paste on tap: enabled"))
        } else {
            // Only shows the standard system prompt when the user clicks it.
            items.append(ClosureMenuItem(title: "Enable Paste on Tap (Accessibility)…") { [weak self] in
                self?.clipboard.requestAccessibility()
            })
        }
        return items
    }

    // MARK: Debug (--debug only; routed by the host)

    func handleDebug(_ command: SegmentCommand) throws {
        let slot = command.target ?? "r0"
        switch command.name {
        case "tap", "longpress":
            guard debugAction(slot: slot, longPress: command.name == "longpress") else { throw SegmentError.failed("no entry in slot \(slot)") }
        case "detail":
            guard debugDetail(slot: slot) else { throw SegmentError.failed("no entry with transforms in slot \(slot)") }
        case "transform":
            let t = command.text ?? ""
            guard debugTransform(slot: slot, transform: t) else { throw SegmentError.failed("transform \(t) not applicable to slot \(slot)") }
        case "clear":
            clearTapped()
        case "write":
            let types = (command.args["types"] ?? "").split(separator: ",").map(String.init)
            guard clipboard.debugWrite(text: command.text, types: types, imageSize: command.args["image_size"].flatMap { Int($0) }) else {
                throw SegmentError.failed("write refused (not a private debug pasteboard)")
            }
            clipboard.poll()   // capture now rather than up to 0.5 s later
        default:
            throw SegmentError.unknownCommand(command.name)
        }
    }

    /// Open the transform row for `slot` (through the chevron if it is on the bar).
    private func debugDetail(slot: String) -> Bool {
        guard let entry = clipboard.history.entry(slot: slot), !clipboard.offers(for: entry.id).isEmpty else { return false }
        if let view = views[slot], modeOnScreen, detailId == nil {
            view.simulateAccessoryTap()
        } else {
            openDetail(entry.id, via: "debug-clip")
        }
        return true
    }

    /// Apply a transform to `slot` (through its button if that row is on the bar).
    private func debugTransform(slot: String, transform: String) -> Bool {
        guard let entry = clipboard.history.entry(slot: slot),
              clipboard.offers(for: entry.id).contains(where: { $0.id == transform }) else { return false }
        if let view = views["t:\(transform)"], modeOnScreen, detailId == entry.id {
            view.simulateTap()
        } else {
            transformTapped(entry.id, transform: transform, via: "debug-clip")
        }
        return true
    }

    /// Act on the entry in `slot` through the same paths as a touch.
    private func debugAction(slot: String, longPress: Bool) -> Bool {
        guard let entry = clipboard.history.entry(slot: slot) else { return false }
        if let view = views[slot], modeOnScreen {
            longPress ? view.simulateLongPress() : view.simulateTap()   // through the on-bar view
        } else if longPress {
            entryLongPressed(entry.id, via: "debug-clip")
        } else {
            entryTapped(entry.id, via: "debug-clip")
        }
        return true
    }

    func snapshot(modeShown: Bool) -> (any Encodable)? {
        clipboard.snapshot(modeShown: modeShown, detailSlot: detailSlot)
    }
}
