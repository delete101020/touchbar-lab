import AppKit
import BarConfig
import BreakCore
import TouchBarKit

/// Break and water reminders: a compact launcher (icon + thin progress hint), a mode with
/// work time, "I took a break" / "Snooze 10 min", the water count with "Drank", and
/// "Pause reminders 1 h"; a Control Strip sign while a reminder is due; a menu section,
/// debug commands and a status slice. Logic lives in BreaksController / BreakCore.
///
/// A nudge never makes a sound, never opens a window and never covers a permission
/// request: it is held back while one is pending (and during a meeting), and is shown as
/// a short flash only when the bar is collapsed or already in this mode. When the bar
/// is in use (home bar or another segment's mode) it stays on the launcher and strip.
@MainActor
final class BreaksSegment: NSObject, BarSegment, ClaudeAware {
    let id = "breaks"
    var hasMode: Bool { true }

    let breaks: BreaksController
    private weak var host: SegmentHost?
    /// Views updated in place on each sample.
    private weak var statusLabel: NSTextField?
    private weak var drain: DrainBar?
    private weak var launcherHint: DrainBar?
    private weak var pauseButton: NSButton?
    private var flashShowing = false

    static let breakColor = NSColor.systemOrange
    static let waterColor = NSColor.systemCyan

    static func make(_ env: SegmentEnvironment) -> BreaksSegment {
        BreaksSegment(BreaksController(debug: env.debug))
    }

    init(_ breaks: BreaksController) {
        self.breaks = breaks
        super.init()
        breaks.onChange = { [weak self] in self?.host?.refreshContent() }
        breaks.onTick = { [weak self] in self?.tick() }
        breaks.onNudge = { [weak self] kinds in self?.nudge(kinds) }
    }

    func attach(to host: SegmentHost) { self.host = host }
    func configure(_ config: ConfigSection) { breaks.apply(BreakSettings.read(config)) }
    func start() { breaks.start() }
    func stop() {
        breaks.stop()
        host?.refreshContent()
    }

    // MARK: Claude

    func claudeDidChange(_ claude: ClaudeContext) {
        breaks.setPermissionPending(claude.permissionPending)
    }

    // MARK: Nudge

    private func nudge(_ kinds: [BreakKind]) {
        guard let host else { return }
        let text: String
        switch (kinds.contains(.breakTime), kinds.contains(.water)) {
        case (true, true): text = "Time for a short break — and a glass of water"
        case (true, false): text = "You've worked \(Self.duration(breaks.tracker.workedSeconds)) — time for a short break"
        default: text = "Time for a glass of water"
        }
        // Belt and braces: the controller already holds nudges back while one is pending.
        guard !breaks.permissionPending else { return }
        if host.isModeActive(self) {
            host.flash(text, in: self, thenExit: false)
        } else if !host.isPresented {
            // Collapsed: pop up briefly, then return to the collapsed strip.
            host.enterMode(self, via: "nudge")
            host.flash(text, in: self, thenExit: true)
        } else {
            host.log("breaks: bar in use; nudge shown on the launcher and strip only")
        }
    }

    // MARK: Indicators

    private func tick() {
        host?.refreshStrip()
        launcherHint?.progress = breaks.tracker.breakProgress
        drain?.progress = breaks.tracker.breakProgress
        if !flashShowing { statusLabel?.stringValue = statusText }
        pauseButton?.title = pauseTitle
    }

    /// "☕︎" (orange) while the break reminder is due, "💧" while the water one is.
    func stripIndicator() -> NSAttributedString? {
        let t = breaks.now, tr = breaks.tracker
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let s = NSMutableAttributedString()
        if tr.breakDue(now: t) {
            s.append(NSAttributedString(string: "☕︎", attributes: [.foregroundColor: Self.breakColor, .font: font]))
        }
        if tr.waterDue(now: t) {
            s.append(NSAttributedString(string: "💧", attributes: [.font: font]))
        }
        return s.length == 0 ? nil : s
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let m = Int(max(0, seconds) / 60)
        return m >= 60 ? String(format: "%dh%02d", m / 60, m % 60) : "\(m)m"
    }

    private var statusText: String {
        let t = breaks.now, tr = breaks.tracker
        guard tr.settings.breakEnabled else { return "Break reminder off" }
        let worked = "Worked \(Self.duration(tr.workedSeconds))"
        switch tr.phase(now: t) {
        case .paused:
            return "\(worked) · paused \(Self.duration(tr.pausedUntil.map { $0.timeIntervalSince(t) + 59 } ?? 0))"
        case .breakDue:
            return "\(worked) — time for a break"
        case .snoozed:
            return "\(worked) · snoozed \(Self.duration(tr.snoozedUntil.map { $0.timeIntervalSince(t) + 59 } ?? 0))"
        case .idle, .working:
            let left = tr.settings.workSeconds - tr.workedSeconds
            return "\(worked) · break in \(Self.duration(left + 59))"
        }
    }

    private var pauseTitle: String {
        let t = breaks.now
        guard let until = breaks.tracker.pausedUntil, until > t else { return "Pause reminders 1 h" }
        return "Resume (\(Self.duration(until.timeIntervalSince(t) + 59)) left)"
    }

    private var tint: NSColor {
        let t = breaks.now, tr = breaks.tracker
        if tr.isPaused(now: t) { return .systemGray }
        if tr.breakDue(now: t) { return Self.breakColor }
        return .systemGreen
    }

    // MARK: Views

    /// Icon only (the home bar is shared by several launchers), with a 2 pt hint of the
    /// way to the next break along the bottom.
    func makeLauncher() -> NSView? {
        let t = breaks.now, tr = breaks.tracker
        let symbol: String, color: NSColor
        if tr.isPaused(now: t) {
            symbol = "figure.walk"; color = .systemGray
        } else if tr.breakDue(now: t) {
            symbol = "figure.walk"; color = Self.breakColor
        } else if tr.waterDue(now: t) {
            symbol = "drop.fill"; color = Self.waterColor
        } else {
            symbol = "figure.walk"; color = .white
        }
        let b = NSButton(image: BarSymbol.image(symbol, color: color), target: self, action: #selector(launcherTapped))
        b.bezelStyle = .rounded
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 44).isActive = true

        let container = HintContainer()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(b)
        let hint = DrainBar(progress: tr.breakProgress, width: 26, height: 2,
                            tint: tr.breakDue(now: t) ? Self.breakColor : NSColor(white: 0.75, alpha: 1))
        hint.isHidden = !tr.settings.breakEnabled || tr.isPaused(now: t)
        container.addSubview(hint)
        container.button = b
        NSLayoutConstraint.activate([
            b.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            b.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            b.topAnchor.constraint(equalTo: container.topAnchor),
            b.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            hint.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            hint.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -3),
        ])
        launcherHint = hint
        return container
    }

    func makeModeView(flash: String?) -> NSView? {
        let t = breaks.now, tr = breaks.tracker
        flashShowing = flash != nil
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY

        let back = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!,
                            target: self, action: #selector(backTapped))
        back.bezelStyle = .rounded
        row.addArrangedSubview(back)

        // Break: icon, status (or the flash), progress towards the next break.
        row.addArrangedSubview(BarSymbol.view("figure.walk", color: tint))
        let label = NSTextField(labelWithString: flash ?? statusText)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        label.textColor = flash == nil ? (tr.breakDue(now: t) ? Self.breakColor : .white)
                                       : (tr.breakDue(now: t) ? Self.breakColor : Self.waterColor)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(label)
        statusLabel = label
        if tr.settings.breakEnabled {
            let bar = DrainBar(progress: tr.breakProgress, width: 80, tint: tint)
            row.addArrangedSubview(bar)
            drain = bar
            row.addArrangedSubview(button("I took a break", #selector(tookBreakTapped)))
            row.addArrangedSubview(button("Snooze 10 min", #selector(snoozeTapped)))
        }

        // Water: count and "Drank".
        if tr.settings.waterEnabled {
            let due = tr.waterDue(now: t)
            row.addArrangedSubview(BarSymbol.view("drop.fill", color: due ? Self.waterColor : .lightGray))
            let count = NSTextField(labelWithString: "\(tr.glasses)/\(tr.settings.dailyGoal)")
            count.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            count.textColor = tr.glasses >= tr.settings.dailyGoal ? .systemGreen : (due ? Self.waterColor : .white)
            row.addArrangedSubview(count)
            row.addArrangedSubview(button("Drank", #selector(drankTapped)))
        }

        let pause = button(pauseTitle, #selector(pauseTapped))
        row.addArrangedSubview(pause)
        pauseButton = pause
        return row
    }

    func modeDidEnd() { flashShowing = false }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        return b
    }

    @objc private func launcherTapped() { host?.enterMode(self, via: "launcher") }
    @objc private func backTapped() { host?.exitMode(self, via: "back-button") }
    @objc private func tookBreakTapped() { breaks.tookBreak(via: "touchbar") }
    @objc private func snoozeTapped() { breaks.snooze(via: "touchbar") }
    @objc private func drankTapped() { breaks.drank(via: "touchbar") }
    @objc private func pauseTapped() { breaks.togglePause(via: "touchbar") }

    // MARK: Menu

    func menuItems() -> [NSMenuItem] {
        let t = breaks.now, tr = breaks.tracker
        var parts: [String] = []
        if tr.settings.breakEnabled { parts.append("worked \(Self.duration(tr.workedSeconds))") }
        if tr.settings.waterEnabled { parts.append("water \(tr.glasses)/\(tr.settings.dailyGoal)") }
        if tr.isPaused(now: t) { parts.append("paused") }
        var items: [NSMenuItem] = [.label("Breaks — \(parts.isEmpty ? "off" : parts.joined(separator: " · "))")]
        if tr.settings.breakEnabled {
            items.append(ClosureMenuItem(title: "I Took a Break") { [weak self] in self?.breaks.tookBreak(via: "menu") })
            items.append(ClosureMenuItem(title: "Snooze Break 10 min") { [weak self] in self?.breaks.snooze(via: "menu") })
        }
        if tr.settings.waterEnabled {
            items.append(ClosureMenuItem(title: "Drank a Glass of Water") { [weak self] in self?.breaks.drank(via: "menu") })
        }
        items.append(ClosureMenuItem(title: tr.isPaused(now: t) ? "Resume Reminders" : "Pause Reminders 1 h") { [weak self] in
            self?.breaks.togglePause(via: "menu")
        })
        items.append(ClosureMenuItem(title: "Breaks on Touch Bar", enabled: host?.canPresent ?? false) { [weak self] in
            guard let self else { return }
            self.host?.enterMode(self, via: "menu")
        })
        return items
    }

    // MARK: Debug (--debug only; routed by the host)

    /// `sample <idleSeconds> [--arg advance=<s>]`, `advance <minutes> [--arg away=1]`,
    /// `force break|water`, `took-break`, `snooze`, `drank`, `pause`, `resume`,
    /// `glasses <n>`, `away begin|end`, `mic on|off|real`, `real`, `reset`.
    func handleDebug(_ command: SegmentCommand) throws {
        let b = breaks
        switch command.name {
        case "sample":
            guard let idle = command.text.flatMap(Double.init), idle >= 0 else {
                throw SegmentError.invalidArgument("sample \(command.text ?? "nil") (idle seconds)")
            }
            let adv = command.args["advance"].flatMap(Double.init) ?? BreakTuning.sampleInterval
            guard adv >= 0, adv <= 86_400 else { throw SegmentError.invalidArgument("advance \(adv)") }
            b.debugSample(idle: idle, advance: adv)
        case "advance":
            guard let m = command.text.flatMap(Double.init), m > 0, m <= 24 * 60 else {
                throw SegmentError.invalidArgument("advance \(command.text ?? "nil") (minutes, 0 < m <= 1440)")
            }
            let away = ["1", "true", "yes"].contains(command.args["away"] ?? "")
            b.debugAdvance(seconds: m * 60, away: away)
        case "force":
            switch command.text {
            case "break": b.debugForce(.breakTime)
            case "water": b.debugForce(.water)
            default: throw SegmentError.invalidArgument("force \(command.text ?? "nil") (break|water)")
            }
        case "took-break": b.tookBreak(via: "debug")
        case "snooze": b.snooze(via: "debug")
        case "drank": b.drank(via: "debug")
        case "pause": if !b.tracker.isPaused(now: b.now) { b.togglePause(via: "debug") }
        case "resume": if b.tracker.isPaused(now: b.now) { b.togglePause(via: "debug") }
        case "glasses":
            guard let n = command.text.flatMap(Int.init), n >= 0 else { throw SegmentError.invalidArgument("glasses \(command.text ?? "nil")") }
            b.debugGlasses(n)
        case "away":
            switch command.text {
            case "begin": b.debugAway(true)
            case "end": b.debugAway(false)
            default: throw SegmentError.invalidArgument("away \(command.text ?? "nil") (begin|end)")
            }
        case "mic":
            switch command.text {
            case "on": b.debugMic(true)
            case "off": b.debugMic(false)
            case "real": b.debugMic(nil)
            default: throw SegmentError.invalidArgument("mic \(command.text ?? "nil")")
            }
        case "real": b.debugReal()
        case "reset": b.debugReset()
        default:
            throw SegmentError.unknownCommand(command.name)
        }
    }

    func snapshot(modeShown: Bool) -> (any Encodable)? {
        breaks.snapshot(modeShown: modeShown)
    }
}

/// The launcher: the progress hint is drawn over the button but never takes its touches.
private final class HintContainer: NSView {
    weak var button: NSButton?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v is DrainBar ? button : v
    }
}
