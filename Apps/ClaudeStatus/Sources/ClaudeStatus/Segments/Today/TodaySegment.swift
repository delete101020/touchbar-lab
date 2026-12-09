import AppKit
import BarConfig
import ClaudeStatusCore
import NotesCore
import TouchBarKit

/// Today's tasks: a short list (3 by default) on the bar. Tap a task to mark it done, hold
/// to delete it, "+" to add one through the floating input panel. The launcher shows
/// `done/total`. Stored as JSON (0600) in the app's support directory; on a new day done
/// tasks are dropped and undone ones carried over (config `carryOver`).
/// PRIVACY: logs and the status slice hold counts and lengths only, never task text
/// (except under `--debug`, where the list is a debug file).
@MainActor
final class TodaySegment: NSObject, BarSegment {
    let id = "today"
    var hasMode: Bool { true }

    private weak var host: SegmentHost?
    private(set) var book: TodayBook
    private let debug: Bool
    /// Debug only: shifts "today" by whole days (`day-offset`), to exercise the rollover.
    private let offset: DayOffset
    private var lastAction: String?
    private var configured = false
    private var views: [String: PressableItemView] = [:]
    private var dayObserver: NSObjectProtocol?

    /// The clock's day shift, read by the (Sendable) clock closure.
    final class DayOffset: @unchecked Sendable {
        private let lock = NSLock()
        private var _days = 0
        var days: Int {
            get { lock.lock(); defer { lock.unlock() }; return _days }
            set { lock.lock(); _days = newValue; lock.unlock() }
        }
    }

    /// File: `<support dir>/today.json`; under `--debug` `today-debug.json`, in
    /// `--debug-today-dir DIR` if given.
    static func make(_ env: SegmentEnvironment) -> TodaySegment {
        var dir = Paths.supportDir
        if let d = env.value("--debug-today-dir") {
            if env.debug { dir = (d as NSString).standardizingPath } else { log("--debug-today-dir ignored: it requires --debug") }
        }
        let path = (dir as NSString).appendingPathComponent(env.debug ? "today-debug.json" : "today.json")
        return TodaySegment(store: TodayStore(path: path), debug: env.debug)
    }

    init(store: TodayStore, debug: Bool) {
        let offset = DayOffset()
        self.offset = offset
        self.debug = debug
        let clock = DayClock(now: { Date().addingTimeInterval(TimeInterval(offset.days) * 86_400) })
        book = TodayBook(store: store, clock: clock)
        super.init()
        if book.loadedUnreadable { log("today: \(store.path) could not be read; starting an empty list (the file is replaced on the next change)") }
        log("today: \(book.list.total) task(s) for \(book.list.day) from \(store.path)")
    }

    func attach(to host: SegmentHost) { self.host = host }

    func configure(_ config: ConfigSection) {
        let s = TodaySettings.read(config)
        guard s != book.settings || !configured else { return }
        book.settings = s
        configured = true
        log("today: settings maxTasks=\(s.maxTasks) carryOver=\(s.carryOver) hotkey=\(s.hotKey?.description ?? "none")")
        host?.refreshContent()
    }

    func start() {
        rollOverIfNeeded(reason: "start")
        dayObserver = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rollOverIfNeeded(reason: "day changed") }
        }
    }

    func stop() {
        if let o = dayObserver { NotificationCenter.default.removeObserver(o) }
        dayObserver = nil
        if QuickInputPanel.shared.owner == id { QuickInputPanel.shared.cancel(reason: "cancelled (segment stopped)") }
        views = [:]
    }

    var hotKeys: [SegmentHotKey] {
        guard let spec = book.settings.hotKey else { return [] }
        return [SegmentHotKey(spec, note: "add task") { [weak self] in
            guard let self else { return }
            if QuickInputPanel.shared.owner == self.id {
                QuickInputPanel.shared.cancel(reason: "cancelled (hotkey)")
            } else {
                self.host?.enterMode(self, via: "hotkey")
                self.newTask(via: "hotkey")
            }
        }]
    }

    func modeDidBegin() { rollOverIfNeeded(reason: "mode") }
    func modeDidEnd() { views = [:] }

    private func rollOverIfNeeded(reason: String) {
        let before = book.list
        guard book.rollOver() else { return }
        log("today: new day \(book.list.day) (\(reason)): \(book.list.total) of \(before.total) task(s) carried over")
        logSaveError()
        host?.refreshContent()
    }

    private func logSaveError() {
        if let e = book.saveError { log("today: saving FAILED: \(e)") }
    }

    // MARK: Actions

    func newTask(via source: String) {
        rollOverIfNeeded(reason: "add")
        guard !book.isFull else {
            lastAction = "add refused: list full"
            flash("List is full (\(book.settings.maxTasks))")
            return
        }
        log("today: new task via \(source)")
        QuickInputPanel.shared.present(.init(
            owner: id,
            prompt: "New task for today (\(book.list.total + 1) of \(book.settings.maxTasks))",
            placeholder: "Type a task · Return adds · Esc cancels",
            onCommit: { [weak self] text in self?.addTask(text, via: "panel") },
            onCancel: { [weak self] in self?.lastAction = "panel cancelled" }))
    }

    @discardableResult
    func addTask(_ text: String, via source: String) -> TodayList.AddResult {
        let r = book.add(text)
        switch r {
        case .added:
            lastAction = "added len=\(book.list.tasks.last?.text.count ?? 0) via \(source)"
            host?.refreshContent()
        case .empty:
            lastAction = "empty task ignored (via \(source))"
        case .full:
            lastAction = "add refused: list full (via \(source))"
            flash("List is full (\(book.settings.maxTasks))")
        }
        log("today: \(lastAction!) (\(book.list.doneCount)/\(book.list.total))")
        logSaveError()
        return r
    }

    @discardableResult
    func toggleTask(_ id: UUID, via source: String) -> Bool {
        guard let done = book.toggle(id) else { return false }
        lastAction = "\(done ? "done" : "undone") via \(source)"
        log("today: task \(lastAction!) (\(book.list.doneCount)/\(book.list.total))")
        logSaveError()
        host?.refreshContent()
        if done, book.list.doneCount == book.list.total { flash("All done for today") }
        return true
    }

    @discardableResult
    func deleteTask(_ id: UUID, via source: String) -> Bool {
        guard let t = book.delete(id) else { return false }
        lastAction = "deleted len=\(t.text.count) via \(source)"
        log("today: task \(lastAction!) (\(book.list.doneCount)/\(book.list.total))")
        logSaveError()
        host?.refreshContent()
        flash("Task deleted")
        return true
    }

    private func flash(_ message: String) {
        guard let host, host.isModeActive(self) else { return }
        host.flash(message, in: self, thenExit: false)
    }

    @objc private func backTapped() { host?.exitMode(self, via: "back-button") }
    @objc private func plusTapped() { newTask(via: "touchbar") }
    @objc private func launcherTapped() { host?.enterMode(self, via: "launcher") }

    // MARK: Views

    func makeLauncher() -> NSView? {
        let l = book.list
        let allDone = l.total > 0 && l.doneCount == l.total
        let b = NSButton(title: l.total > 0 ? "\(l.doneCount)/\(l.total)" : "",
                         image: BarSymbol.image("checklist", color: allDone ? .systemGreen : .white),
                         target: self, action: #selector(launcherTapped))
        b.imagePosition = .imageLeading
        b.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        b.bezelStyle = .rounded
        return b
    }

    private func taskView(_ task: TodayTask, slot: String) -> PressableItemView {
        let mark = BarSymbol.view(task.done ? "checkmark.circle.fill" : "circle",
                                  color: task.done ? .systemGreen : .lightGray)
        let text = task.text.count > 36 ? String(task.text.prefix(35)) + "…" : task.text
        var attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: task.done ? .regular : .medium),
            .foregroundColor: task.done ? NSColor(white: 0.55, alpha: 1) : NSColor.white,
        ]
        if task.done {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attrs[.strikethroughColor] = NSColor(white: 0.55, alpha: 1)
        }
        let label = NSTextField(labelWithAttributedString: NSAttributedString(string: text, attributes: attrs))
        label.lineBreakMode = .byTruncatingTail
        let v = PressableItemView(views: [mark, label])
        if task.done { v.backgroundColor = NSColor(white: 0.15, alpha: 1) }
        let id = task.id
        v.onTap = { [weak self] in self?.toggleTask(id, via: "touchbar-tap") }
        v.onLongPress = { [weak self] in self?.deleteTask(id, via: "touchbar-longpress") }
        views[slot] = v
        return v
    }

    func makeModeView(flash: String?) -> NSView? {
        views = [:]
        let l = book.list
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY

        let back = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!,
                            target: self, action: #selector(backTapped))
        back.bezelStyle = .rounded
        row.addArrangedSubview(back)
        row.addArrangedSubview(BarSymbol.view("checklist", color: .systemGreen))

        if let msg = flash {
            let label = NSTextField(labelWithString: msg)
            label.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
            label.textColor = msg.hasPrefix("List is full") ? .systemOrange : .systemGreen
            row.addArrangedSubview(label)
            return row
        }

        let count = NSTextField(labelWithString: "\(l.doneCount)/\(l.total)")
        count.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        count.textColor = .lightGray
        row.addArrangedSubview(count)

        if l.tasks.isEmpty {
            let label = NSTextField(labelWithString: "No tasks for today — tap + to add one")
            label.textColor = .secondaryLabelColor
            row.addArrangedSubview(label)
        } else {
            let items = l.tasks.enumerated().map { taskView($1, slot: "t\($0)") }
            row.addArrangedSubview(ScrollingStrip.make(items, minWidth: 120, maxWidth: 860))
        }
        if !book.isFull {
            let plus = NSButton(image: BarSymbol.image("plus", color: .systemGreen), target: self, action: #selector(plusTapped))
            plus.bezelStyle = .rounded
            row.addArrangedSubview(plus)
        }
        return row
    }

    // MARK: Menu

    func menuItems() -> [NSMenuItem] {
        let l = book.list
        let hk = book.settings.hotKey.map { "  (\($0.description))" } ?? ""
        return [
            .label("Today — \(l.doneCount)/\(l.total) done"),
            ClosureMenuItem(title: "Add Task…\(hk)", enabled: !book.isFull) { [weak self] in self?.newTask(via: "menu") },
            ClosureMenuItem(title: "Today on Touch Bar", enabled: host?.canPresent ?? false) { [weak self] in
                guard let self else { return }
                self.host?.enterMode(self, via: "menu")
            },
        ]
    }

    // MARK: Debug (--debug only; routed by the host). The list is today-debug.json.

    func handleDebug(_ command: SegmentCommand) throws {
        let panel = QuickInputPanel.shared
        let slot = command.target ?? command.text ?? "t0"
        switch command.name {
        case "add":
            switch addTask(command.text ?? "", via: "debug") {
            case .added: break
            case .empty: throw SegmentError.failed("empty task")
            case .full: throw SegmentError.failed("list full")
            }
        case "toggle", "tap", "delete", "longpress":
            guard let task = book.list.task(slot: slot) else { throw SegmentError.failed("no task in slot \(slot)") }
            let delete = command.name == "delete" || command.name == "longpress"
            if let v = views[slot], host?.isPresented == true, host?.isModeActive(self) == true {
                delete ? v.simulateLongPress() : v.simulateTap()   // through the on-bar view
            } else if delete {
                deleteTask(task.id, via: "debug")
            } else {
                toggleTask(task.id, via: "debug")
            }
        case "new":
            newTask(via: "debug")
        case "submit":
            guard panel.owner == id else { throw SegmentError.failed("no today panel open") }
            _ = panel.debugCommit(command.text ?? "")
        case "cancel":
            guard panel.owner == id else { throw SegmentError.failed("no today panel open") }
            panel.cancel(reason: "cancelled (debug)")
        case "clear":
            book.removeAll()
            lastAction = "cleared"
            logSaveError()
            host?.refreshContent()
        case "day-offset":
            guard let n = command.text.flatMap(Int.init), abs(n) <= 3650 else { throw SegmentError.invalidArgument("day-offset \(command.text ?? "nil")") }
            offset.days = n
            rollOverIfNeeded(reason: "debug day-offset \(n)")
            host?.refreshContent()
        default:
            throw SegmentError.unknownCommand(command.name)
        }
    }

    struct Snapshot: Encodable {
        struct Item: Encodable {
            let slot: String
            let done: Bool
            let length: Int
            let text: String?
        }
        let modeShown: Bool
        let day: String
        let total: Int
        let done: Int
        let maxTasks: Int
        let full: Bool
        let carryOver: Bool
        let tasks: [Item]
        let file: String?
        let dayOffset: Int?
        let hotKey: String?
        let panelOpen: Bool
        let lastAction: String?
    }

    func snapshot(modeShown: Bool) -> (any Encodable)? {
        let l = book.list
        return Snapshot(modeShown: modeShown, day: l.day, total: l.total, done: l.doneCount,
                        maxTasks: book.settings.maxTasks, full: book.isFull, carryOver: book.settings.carryOver,
                        tasks: l.tasks.enumerated().map { Snapshot.Item(slot: "t\($0)", done: $1.done, length: $1.text.count,
                                                                         text: debug ? $1.text : nil) },
                        file: debug ? book.store?.path : nil,
                        dayOffset: debug ? offset.days : nil,
                        hotKey: book.settings.hotKey?.configString,
                        panelOpen: QuickInputPanel.shared.owner == id,
                        lastAction: lastAction)
    }
}
