import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ClaudeStatusCore
import ClipboardCore

/// Watches a pasteboard, keeps the in-memory history + persisted pins, and performs
/// "paste on tap". PRIVACY: never log clipboard contents — kind and length only.
@MainActor
final class ClipboardController {
    /// Default global hotkey: Control-Option-Command-V. Change here.
    static let hotKeyCode = UInt32(kVK_ANSI_V)
    static let hotKeyModifiers = UInt32(controlKey | optionKey | cmdKey)
    static let hotKeyDescription = "⌃⌥⌘V"

    static let pollInterval: TimeInterval = 0.5
    static let thumbnailSize = NSSize(width: 44, height: 26)   // points; rendered at 2x

    let pasteboard: NSPasteboard
    /// True when watching a private debug pasteboard (fake test content only).
    let isPrivate: Bool
    private(set) var history = ClipHistory()
    private let pinStore: PinStore
    private var lastChangeCount: Int
    private var timer: Timer?
    private(set) var lastAction: String?
    /// Applicable transforms per entry (results included). In memory only, like the history.
    private var offerCache: [UUID: (content: ClipContent, offers: [TransformOffer])] = [:]

    /// Called after the history/pins change.
    var onChange: (() -> Void)?

    enum TapOutcome { case pasted, copiedOnly, failed }

    init(pasteboard: NSPasteboard, isPrivate: Bool) {
        self.pasteboard = pasteboard
        self.isPrivate = isPrivate
        let file = isPrivate ? "clipboard-pins-debug.json" : "clipboard-pins.json"
        pinStore = PinStore(path: (Paths.supportDir as NSString).appendingPathComponent(file))
        lastChangeCount = pasteboard.changeCount
        history.setPins(pinStore.load())
        log("clipboard: watching \(isPrivate ? "PRIVATE debug pasteboard \(pasteboard.name.rawValue)" : "general pasteboard"); \(history.pins.count) pin(s) loaded from \(pinStore.path)")
    }

    func start() {
        // Content present at launch is not captured (history starts empty).
        let t = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() { timer?.invalidate(); timer = nil }

    var accessibilityTrusted: Bool { AXIsProcessTrusted() }
    /// Keystroke synthesis is never allowed while watching a private debug pasteboard.
    var synthesisAllowed: Bool { !isPrivate }

    // MARK: Capture

    func poll() {
        let cc = pasteboard.changeCount
        guard cc != lastChangeCount else { return }
        lastChangeCount = cc
        let types = pasteboard.types?.map(\.rawValue) ?? []
        // Decide on markers BEFORE reading any content.
        let markerOnly = ClipCapture.decide(PasteboardRead(changeCount: cc, types: types))
        if case .skip(let reason) = markerOnly, reason != .unsupported {
            log("clipboard: skipped change #\(cc): \(reason)")
            return
        }
        let read = readContent(changeCount: cc, types: types)
        switch ClipCapture.decide(read) {
        case .skip(let reason):
            log("clipboard: skipped change #\(cc): \(reason)")
        case .capture(let content):
            let r = history.record(content)
            log("clipboard: captured \(content.kind.name) len=\(content.length) (\(r))")
            onChange?()
        }
    }

    private func readContent(changeCount: Int, types: [String]) -> PasteboardRead {
        var read = PasteboardRead(changeCount: changeCount, types: types)
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            read.filePaths = urls.map(\.path)
            return read
        }
        if let s = pasteboard.string(forType: .string) {
            read.string = s
            return read
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff] where types.contains(type.rawValue) {
            guard let data = pasteboard.data(forType: type) else { continue }
            read.imageData = data
            read.imageType = type.rawValue
            if data.count <= ClipCapture.maxImageBytes, let rep = NSBitmapImageRep(data: data) {
                read.imagePixelSize = (rep.pixelsWide, rep.pixelsHigh)
                read.thumbnailPNG = Self.thumbnail(rep)
            }
            break
        }
        return read
    }

    static func thumbnail(_ rep: NSBitmapImageRep) -> Data? {
        let w = CGFloat(rep.pixelsWide), h = CGFloat(rep.pixelsHigh)
        guard w > 0, h > 0 else { return nil }
        let scale = min(thumbnailSize.width * 2 / w, thumbnailSize.height * 2 / h, 1)
        let tw = max(1, Int(w * scale)), th = max(1, Int(h * scale))
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: tw, pixelsHigh: th, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        rep.draw(in: NSRect(x: 0, y: 0, width: tw, height: th))
        NSGraphicsContext.restoreGraphicsState()
        return out.representation(using: .png, properties: [:])
    }

    // MARK: User actions

    /// Tap: put the entry on the pasteboard, then (if allowed and trusted) Cmd+V.
    func tap(id: UUID) -> TapOutcome {
        guard let entry = history.entry(id: id) else { return .failed }
        write(entry.content)
        // A tapped recent entry becomes the newest (pins stay where they are).
        if !history.isPinned(id) { history.record(entry.content) }
        return paste(label: "tap: copied \(entry.content.kind.name) len=\(entry.content.length)")
    }

    /// Applicable transforms for an entry (cached; bounded by ClipTransforms.maxInputBytes).
    func offers(for id: UUID) -> [TransformOffer] {
        guard let entry = history.entry(id: id) else { return [] }
        if let c = offerCache[id], c.content.sameContent(as: entry.content) { return c.offers }
        let start = Date()
        let offers = ClipTransforms.offers(for: entry.content)
        let ms = Date().timeIntervalSince(start) * 1000
        if ms > 20 { log(String(format: "clipboard: transforms for %@ len=%d took %.0f ms", entry.content.kind.name, entry.content.length, ms)) }
        offerCache[id] = (entry.content, offers)
        let live = Set(history.recent.map(\.id) + history.pins.map(\.id))
        offerCache = offerCache.filter { live.contains($0.key) }
        return offers
    }

    /// Pastes a transform's result. The result becomes the newest entry; the
    /// original entry stays where it is, unchanged.
    func applyTransform(id: UUID, transform: String) -> TapOutcome {
        guard let entry = history.entry(id: id),
              let offer = offers(for: id).first(where: { $0.id == transform }) else { return .failed }
        let result = ClipContent.text(offer.result, kind: ClipClassifier.classify(offer.result))
        write(result)
        history.record(result)
        return paste(label: "transform \(offer.id): \(entry.content.kind.name) len=\(entry.content.length) -> \(result.kind.name) len=\(result.length)")
    }

    /// Shared tail of tap/transform: the pasteboard already holds the content.
    private func paste(label: String) -> TapOutcome {
        let decision = PasteDecision.decide(accessibilityTrusted: accessibilityTrusted, synthesisAllowed: synthesisAllowed)
        switch decision {
        case .copyAndPaste:
            lastAction = "\(label), Cmd+V posted"
            log("clipboard: \(lastAction!)")
            onChange?()
            postCommandV()
            return .pasted
        case .copyOnly(let reason):
            lastAction = "\(label), no keystroke (\(reason))"
            log("clipboard: \(lastAction!)")
            onChange?()
            return .copiedOnly
        }
    }

    func togglePin(id: UUID) -> PinResult {
        let result = history.togglePin(id: id)
        lastAction = "longpress: \(result)"
        log("clipboard: \(lastAction!) (pins=\(history.pins.count))")
        if result == .pinned || result == .unpinned { savePins() }
        onChange?()
        return result
    }

    func clearHistory() {
        history.clearHistory()
        offerCache = offerCache.filter { id, _ in history.isPinned(id) }
        lastAction = "clear"
        log("clipboard: history cleared (pins kept: \(history.pins.count))")
        onChange?()
    }

    private func savePins() {
        do { try pinStore.save(history.pinnedTexts) } catch { log("clipboard: saving pins FAILED: \(error)") }
    }

    /// Writes an entry, tagged with our marker so the poller ignores it.
    private func write(_ content: ClipContent) {
        pasteboard.clearContents()
        switch content {
        case .text(let s, _):
            pasteboard.setString(s, forType: .string)
        case .image(let img):
            pasteboard.setData(img.data, forType: NSPasteboard.PasteboardType(img.type))
        }
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType(ClipCapture.ownMarkerType))
        lastChangeCount = pasteboard.changeCount
    }

    private func postCommandV() {
        // Belt and braces: never synthesize while on a debug pasteboard.
        guard synthesisAllowed, accessibilityTrusted else { return }
        let src = CGEventSource(stateID: .combinedSessionState)
        let v = CGKeyCode(kVK_ANSI_V)
        let down = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    /// Menu bar item: shows the standard system Accessibility prompt. User-initiated only.
    func requestAccessibility() {
        let key = "AXTrustedCheckOptionPrompt" as CFString   // kAXTrustedCheckOptionPrompt
        let trusted = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        log("clipboard: Accessibility prompt requested by user (trusted=\(trusted))")
    }

    // MARK: Debug (private pasteboard only)

    /// Simulates another app copying. Refused unless watching a private pasteboard.
    func debugWrite(text: String?, types: [String], imageSize: Int?) -> Bool {
        guard isPrivate else {
            log("debug-clip write REFUSED: not watching a private debug pasteboard")
            return false
        }
        pasteboard.clearContents()
        if let text { pasteboard.setString(text, forType: .string) }
        if let n = imageSize, n > 0, let png = Self.fakeImage(side: n) {
            pasteboard.setData(png, forType: .png)
        }
        for t in types { pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType(t)) }
        return true
    }

    static func fakeImage(side: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        NSColor.systemOrange.setFill()
        NSBezierPath(ovalIn: NSRect(x: side / 4, y: side / 4, width: side / 2, height: side / 2)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: Status

    func snapshot(modeShown: Bool, detailSlot: String? = nil) -> ClipSnapshot {
        var slot: String?, kind: String?, length: Int?
        // Only inspect the watched pasteboard when it is the private debug one.
        if isPrivate {
            let types = pasteboard.types?.map(\.rawValue) ?? []
            var read = readContent(changeCount: pasteboard.changeCount, types: types)
            read.types = types.filter { $0 != ClipCapture.ownMarkerType }
            if case .capture(let c) = ClipCapture.decide(read) {
                slot = history.slot(matching: c); kind = c.kind.name; length = c.length
            }
        }
        return ClipSnapshot(mode: isPrivate ? "debug-private" : "general",
                            recent: ClipSnapshot.items(history.recent, prefix: "r", includePreview: isPrivate,
                                                       transforms: { self.offers(for: $0.id).map(\.id) }),
                            pins: ClipSnapshot.items(history.pins, prefix: "p", includePreview: isPrivate,
                                                     transforms: { self.offers(for: $0.id).map(\.id) }),
                            pasteboardSlot: slot, pasteboardKind: kind, pasteboardLength: length,
                            accessibilityTrusted: accessibilityTrusted, keystrokeSynthesisAllowed: synthesisAllowed,
                            clipboardModeShown: modeShown, lastAction: lastAction, detailSlot: detailSlot)
    }
}

/// Global hotkey via Carbon `RegisterEventHotKey` (no Accessibility permission needed).
@MainActor
final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: () -> Void
    /// Each instance gets its own id: every installed handler sees every hotkey press,
    /// so a handler only acts on (and consumes) its own id.
    private let hotKeyID: UInt32
    private static var nextID: UInt32 = 1
    private static let signature = OSType(0x4353_5442)   // 'CSTB'

    init(action: @escaping () -> Void) {
        self.action = action
        hotKeyID = Self.nextID
        Self.nextID += 1
    }

    func register(keyCode: UInt32, modifiers: UInt32) -> OSStatus {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        var status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData, let event else { return OSStatus(eventNotHandledErr) }
            var pressed = EventHotKeyID()
            let got = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            return MainActor.assumeIsolated {
                let me = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
                guard got == noErr, pressed.signature == GlobalHotKey.signature, pressed.id == me.hotKeyID else {
                    return OSStatus(eventNotHandledErr)
                }
                me.action()
                return noErr
            }
        }, 1, &spec, ctx, &handlerRef)
        guard status == noErr else { return status }
        let id = EventHotKeyID(signature: Self.signature, id: hotKeyID)
        status = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        return status
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        hotKeyRef = nil; handlerRef = nil
    }
}
