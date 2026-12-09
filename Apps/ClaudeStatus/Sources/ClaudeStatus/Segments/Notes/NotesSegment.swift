import AppKit
import BarConfig
import ClaudeStatusCore
import ClipboardCore
import NotesCore
import TouchBarKit

/// Quick notes: one line typed into a small floating panel, appended to a daily Markdown
/// file (`<directory>/YYYY-MM-DD.md`, `- HH:mm text`). Launcher tap or ⌃⌥⌘J opens the
/// panel; a long-press on the launcher opens the mode (new note, note from the clipboard,
/// today's last notes, open the file).
/// PRIVACY: logs and the status slice hold kinds and lengths only, never note text (except
/// under `--debug`, where every file is a debug one).
@MainActor
final class NotesSegment: NSObject, BarSegment {
    let id = "notes"
    var hasMode: Bool { true }

    private weak var host: SegmentHost?
    private(set) var settings = NotesSettings()
    /// Under `--debug` notes never go to the configured directory: they go to
    /// `--debug-notes-dir DIR`, or `<support dir>/notes-debug`.
    private let directoryOverride: String?
    private let debug: Bool
    /// The general pasteboard, or (`--debug --debug-pasteboard`) a private one.
    private let pasteboard: NSPasteboard
    private let isPrivatePasteboard: Bool
    let clock: DayClock
    private var lastAction: String?
    private var configured = false
    /// Note views on the bar, by slot (`r0` = newest) — debug taps go through them.
    private var views: [String: PressableItemView] = [:]

    static func make(_ env: SegmentEnvironment) -> NotesSegment {
        var override: String?
        if let dir = env.value("--debug-notes-dir") {
            if env.debug { override = (dir as NSString).standardizingPath } else { log("--debug-notes-dir ignored: it requires --debug") }
        }
        if env.debug && override == nil {
            override = (Paths.supportDir as NSString).appendingPathComponent("notes-debug")
        }
        let isPrivate = env.debug && env.flag("--debug-pasteboard")
        let pb = isPrivate
            ? NSPasteboard(name: NSPasteboard.Name("dev.touchbarlab.ClaudeStatus.notes-debug.\(UUID().uuidString)"))
            : NSPasteboard.general
        return NotesSegment(directoryOverride: override, debug: env.debug, pasteboard: pb, isPrivatePasteboard: isPrivate)
    }

    init(directoryOverride: String?, debug: Bool, pasteboard: NSPasteboard, isPrivatePasteboard: Bool,
         clock: DayClock = DayClock()) {
        self.directoryOverride = directoryOverride
        self.debug = debug
        self.pasteboard = pasteboard
        self.isPrivatePasteboard = isPrivatePasteboard
        self.clock = clock
        super.init()
    }

    var directory: String { directoryOverride ?? settings.directory }
    private var file: NoteFile { NoteFile(directory: directory) }

    func attach(to host: SegmentHost) { self.host = host }

    func configure(_ config: ConfigSection) {
        let s = NotesSettings.read(config)
        guard s != settings || !configured else { return }
        settings = s
        configured = true
        log("notes: settings recent=\(s.recentCount) hotkey=\(s.hotKey?.description ?? "none") directory=\(directory)\(directoryOverride != nil ? " (debug override)" : "")")
    }

    func stop() {
        if QuickInputPanel.shared.owner == id { QuickInputPanel.shared.cancel(reason: "cancelled (segment stopped)") }
        views = [:]
    }

    var hotKeys: [SegmentHotKey] {
        guard let spec = settings.hotKey else { return [] }
        return [SegmentHotKey(spec, note: "new note") { [weak self] in
            guard let self else { return }
            // Pressing it again while the note panel is open closes it.
            if QuickInputPanel.shared.owner == self.id {
                QuickInputPanel.shared.cancel(reason: "cancelled (hotkey)")
            } else {
                self.newNote(via: "hotkey")
            }
        }]
    }

    func modeDidEnd() { views = [:] }

    // MARK: Actions

    /// Opens the input panel; Return appends the line.
    func newNote(via source: String) {
        let name = NoteFormat.fileName(for: clock.now(), calendar: clock.calendar)
        log("notes: new note via \(source)")
        QuickInputPanel.shared.present(.init(
            owner: id,
            prompt: "Quick note → \(name)",
            placeholder: "Type a note · Return saves · Esc cancels",
            onCommit: { [weak self] text in self?.addNote(text, via: "panel") },
            onCancel: { [weak self] in self?.lastAction = "panel cancelled" }))
    }

    /// Appends one note line. Returns false if nothing was written.
    @discardableResult
    func addNote(_ text: String, via source: String) -> Bool {
        do {
            let r = try file.append(text, at: clock.now(), calendar: clock.calendar)
            lastAction = "added len=\(r.length) via \(source)"
            log("notes: \(lastAction!)\(r.created ? " (new day file)" : "")")
            feedback("Note saved")
            return true
        } catch NotesError.empty {
            lastAction = "empty note ignored (via \(source))"
            log("notes: \(lastAction!)")
            return false
        } catch {
            lastAction = "append failed: \(error)"
            log("notes: append FAILED (\(error)) in \(directory)")
            feedback("Couldn't save the note")
            return false
        }
    }

    /// Appends the clipboard's text — only on this explicit request. Concealed / transient
    /// pasteboard content (password managers) is skipped before it is read.
    @discardableResult
    func noteFromClipboard(via source: String) -> Bool {
        let types = pasteboard.types?.map(\.rawValue) ?? []
        if let marker = SensitiveTypes.marker(in: types) {
            lastAction = "from-clipboard skipped: sensitive marker"
            log("notes: from-clipboard skipped (sensitive marker \(marker)) via \(source)")
            feedback("Clipboard content is concealed — skipped")
            return false
        }
        guard let s = pasteboard.string(forType: .string),
              s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            lastAction = "from-clipboard: no text"
            log("notes: from-clipboard: no text on the pasteboard (via \(source))")
            feedback("No text on the clipboard")
            return false
        }
        if s.utf8.count > ClipCapture.maxTextBytes {
            lastAction = "from-clipboard skipped: too large"
            log("notes: from-clipboard skipped: too large (\(s.utf8.count) bytes)")
            feedback("Clipboard text is too large")
            return false
        }
        return addNote(s, via: "clipboard/\(source)")
    }

    /// Copies one of today's notes (`index` 0 = newest) to the clipboard.
    @discardableResult
    func copyNote(_ index: Int, via source: String) -> Bool {
        let notes = recentNotes()
        guard notes.indices.contains(index) else { return false }
        pasteboard.clearContents()
        pasteboard.setString(notes[index].text, forType: .string)
        lastAction = "copied r\(index) len=\(notes[index].text.count)"
        log("notes: \(lastAction!) via \(source)")
        feedback("Copied")
        return true
    }

    /// Opens today's file in the default Markdown app. `dryRun` (debug) only reports.
    func openToday(via source: String, dryRun: Bool = false) {
        let now = clock.now()
        guard file.exists(on: now, calendar: clock.calendar) else {
            lastAction = "open: no file today"
            feedback("No notes today yet")
            return
        }
        let url = URL(fileURLWithPath: file.path(for: now, calendar: clock.calendar))
        if dryRun {
            lastAction = "open (dry run)"
            log("notes: open today's file (dry run) via \(source)")
            return
        }
        let ok = NSWorkspace.shared.open(url)
        lastAction = ok ? "opened today's file" : "open failed"
        log("notes: \(lastAction!) via \(source)")
        if ok, let host, host.isModeActive(self) { host.exitMode(self, via: "after-open") }
    }

    /// A short message on the bar: in the mode if it is up, otherwise the mode opens for
    /// the flash and closes again.
    private func feedback(_ message: String) {
        guard let host else { return }
        if host.isModeActive(self) {
            host.flash(message, in: self, thenExit: false)
        } else {
            host.enterMode(self, via: "feedback")
            host.flash(message, in: self, thenExit: true)
        }
    }

    private func recentNotes() -> [Note] {
        file.recent(on: clock.now(), calendar: clock.calendar, limit: settings.recentCount)
    }

    @objc private func backTapped() { host?.exitMode(self, via: "back-button") }
    @objc private func newTapped() { newNote(via: "touchbar") }
    @objc private func clipboardTapped() { noteFromClipboard(via: "touchbar") }
    @objc private func openTapped() { openToday(via: "touchbar") }

    // MARK: Views

    func makeLauncher() -> NSView? {
        // Icon only (the home bar holds several launchers): tap = new note, hold = mode.
        let v = PressableItemView(views: [BarSymbol.view("square.and.pencil", color: .systemYellow)])
        v.onTap = { [weak self] in self?.newNote(via: "launcher") }
        v.onLongPress = { [weak self] in
            guard let self else { return }
            self.host?.enterMode(self, via: "launcher-longpress")
        }
        return v
    }

    private func button(_ title: String, symbol: String, color: NSColor, action: Selector) -> NSButton {
        let b = NSButton(title: title, image: BarSymbol.image(symbol, color: color), target: self, action: action)
        b.imagePosition = .imageLeading
        b.bezelStyle = .rounded
        return b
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
        row.addArrangedSubview(BarSymbol.view("square.and.pencil", color: .systemYellow))

        if let msg = flash {
            let l = NSTextField(labelWithString: msg)
            l.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
            l.textColor = msg.hasPrefix("Couldn") || msg.contains("skipped") ? .systemOrange : .systemGreen
            row.addArrangedSubview(l)
            return row
        }

        row.addArrangedSubview(button("New", symbol: "plus", color: .systemYellow, action: #selector(newTapped)))
        row.addArrangedSubview(button("From clipboard", symbol: "doc.on.clipboard", color: .white, action: #selector(clipboardTapped)))

        let notes = recentNotes()
        if notes.isEmpty {
            let l = NSTextField(labelWithString: "No notes today")
            l.textColor = .secondaryLabelColor
            row.addArrangedSubview(l)
        } else {
            let items = notes.enumerated().map { i, n -> NSView in
                let time = NSTextField(labelWithString: n.time)
                time.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                time.textColor = .lightGray
                let text = NSTextField(labelWithString: n.text.count > 40 ? String(n.text.prefix(39)) + "…" : n.text)
                text.font = NSFont.systemFont(ofSize: 13)
                text.textColor = .white
                text.lineBreakMode = .byTruncatingTail
                let v = PressableItemView(views: [time, text])
                v.onTap = { [weak self] in self?.copyNote(i, via: "touchbar-tap") }
                views["r\(i)"] = v
                return v
            }
            row.addArrangedSubview(ScrollingStrip.make(items, minWidth: 120, maxWidth: 600))
        }

        let open = button("", symbol: "doc.text", color: .white, action: #selector(openTapped))
        open.toolTip = "Open today's file"
        open.isEnabled = file.exists(on: clock.now(), calendar: clock.calendar)
        row.addArrangedSubview(open)
        return row
    }

    // MARK: Menu

    func menuItems() -> [NSMenuItem] {
        let hk = settings.hotKey.map { "  (\($0.description))" } ?? ""
        let count = file.count(on: clock.now(), calendar: clock.calendar)
        return [
            .label("Quick Notes — \(count) today\(directoryOverride != nil ? " (debug directory)" : "")"),
            ClosureMenuItem(title: "New Note…\(hk)") { [weak self] in self?.newNote(via: "menu") },
            ClosureMenuItem(title: "Open Today's Notes", enabled: count > 0) { [weak self] in self?.openToday(via: "menu") },
            ClosureMenuItem(title: "Quick Notes on Touch Bar", enabled: host?.canPresent ?? false) { [weak self] in
                guard let self else { return }
                self.host?.enterMode(self, via: "menu")
            },
        ]
    }

    // MARK: Debug (--debug only; routed by the host). Notes go to the debug directory.

    func handleDebug(_ command: SegmentCommand) throws {
        let panel = QuickInputPanel.shared
        switch command.name {
        case "add":
            guard addNote(command.text ?? "", via: "debug") else { throw SegmentError.failed("nothing written (\(lastAction ?? ""))") }
        case "new":
            newNote(via: "debug")
        case "submit":
            guard panel.owner == id else { throw SegmentError.failed("no notes panel open") }
            _ = panel.debugCommit(command.text ?? "")
        case "cancel":
            guard panel.owner == id else { throw SegmentError.failed("no notes panel open") }
            panel.cancel(reason: "cancelled (debug)")
        case "write-clipboard":
            guard isPrivatePasteboard else { throw SegmentError.failed("write-clipboard REFUSED: needs --debug-pasteboard (private pasteboard)") }
            pasteboard.clearContents()
            if let t = command.text { pasteboard.setString(t, forType: .string) }
            for t in (command.args["types"] ?? "").split(separator: ",") {
                pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType(String(t)))
            }
        case "from-clipboard":
            // Never read the user's real clipboard from a test command.
            guard isPrivatePasteboard else { throw SegmentError.failed("from-clipboard REFUSED: needs --debug-pasteboard (private pasteboard)") }
            guard noteFromClipboard(via: "debug") else { throw SegmentError.failed(lastAction ?? "not added") }
        case "tap":
            guard isPrivatePasteboard else { throw SegmentError.failed("tap REFUSED: copying needs --debug-pasteboard (private pasteboard)") }
            let slot = command.target ?? command.text ?? "r0"
            guard slot.hasPrefix("r"), let i = Int(slot.dropFirst()) else { throw SegmentError.invalidArgument("slot \(slot)") }
            if let v = views[slot], host?.isPresented == true, host?.isModeActive(self) == true {
                v.simulateTap()
            } else if !copyNote(i, via: "debug") {
                throw SegmentError.failed("no note in slot \(slot)")
            }
        case "open":
            openToday(via: "debug", dryRun: true)
        default:
            throw SegmentError.unknownCommand(command.name)
        }
    }

    struct Snapshot: Encodable {
        struct Item: Encodable {
            let slot: String
            let time: String
            let length: Int
            let text: String?
        }
        let modeShown: Bool
        let todayFile: String
        let todayCount: Int
        let recent: [Item]
        let directory: String?
        let debugDirectory: Bool
        let pasteboard: String
        let hotKey: String?
        let panelOpen: Bool
        let lastAction: String?
    }

    func snapshot(modeShown: Bool) -> (any Encodable)? {
        let now = clock.now()
        let notes = recentNotes()
        return Snapshot(modeShown: modeShown,
                        todayFile: NoteFormat.fileName(for: now, calendar: clock.calendar),
                        todayCount: file.count(on: now, calendar: clock.calendar),
                        recent: notes.enumerated().map { Snapshot.Item(slot: "r\($0)", time: $1.time, length: $1.text.count,
                                                                       text: debug ? $1.text : nil) },
                        directory: debug ? directory : nil,
                        debugDirectory: directoryOverride != nil,
                        pasteboard: isPrivatePasteboard ? "debug-private" : "general",
                        hotKey: settings.hotKey?.configString,
                        panelOpen: QuickInputPanel.shared.owner == id,
                        lastAction: lastAction)
    }
}

extension SegmentEnvironment {
    /// The value of `--name value` or `--name=value` (nil if absent or empty).
    func value(_ name: String) -> String? {
        for (i, a) in arguments.enumerated() {
            if a == name, i + 1 < arguments.count, !arguments[i + 1].hasPrefix("--") { return arguments[i + 1] }
            if a.hasPrefix(name + "="), a.count > name.count + 1 { return String(a.dropFirst(name.count + 1)) }
        }
        return nil
    }
}
