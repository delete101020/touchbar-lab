import AppKit
import BarConfig
import FocusCore
import TouchBarKit

/// The focus-sounds segment: launcher (with minutes left), focus mode, Control Strip sign,
/// menu section, ⌃⌥⌘N, debug commands and status slice. Logic and audio live in
/// FocusController; this file is the bar side only.
@MainActor
final class FocusSegment: NSObject, BarSegment, ClaudeAware {
    let id = "focus"
    var hasMode: Bool { true }

    let focus: FocusController
    private weak var host: SegmentHost?
    /// Views updated in place on each focus tick (no rebuild while the user drags).
    private weak var timeLabel: NSTextField?
    private weak var drain: DrainBar?
    private weak var launcher: NSButton?

    /// `--debug-silent` (requires `--debug`): the audio engine runs but writes silence at
    /// output volume 0. `play` from a debug command is refused without it.
    static func make(_ env: SegmentEnvironment) -> FocusSegment {
        let wants = env.flag("--debug-silent")
        if wants && !env.debug { log("--debug-silent ignored: it requires --debug") }
        return FocusSegment(FocusController(silent: wants && env.debug))
    }

    init(_ focus: FocusController) {
        self.focus = focus
        super.init()
        focus.onStateChange = { [weak self] in self?.host?.refreshContent() }
        focus.onTick = { [weak self] in self?.tick() }
    }

    func attach(to host: SegmentHost) { self.host = host }
    func configure(_ config: ConfigSection) { focus.apply(FocusSettings.read(config)) }
    func start() { focus.start() }
    func stop() {
        focus.shutdown()
        host?.refreshContent()
    }

    var hotKeys: [SegmentHotKey] {
        guard let spec = focus.settings.hotKey else { return [] }
        return [SegmentHotKey(spec, note: "toggles playback") { [weak self] in
            self?.focus.toggle(via: "hotkey")
        }]
    }

    private var presets: [Int] { focus.settings.timerPresets }

    // MARK: Claude (via the host app)

    func claudeDidChange(_ claude: ClaudeContext) {
        // Duck while a permission request is pending.
        focus.setPermissionPending(claude.permissionPending)
    }

    func claudeTurnFinished() { focus.turnFinished() }

    // MARK: Indicators

    /// ~4 Hz while focus audio is active: remaining time, drain bar, indicators.
    private func tick() {
        host?.refreshStrip()
        drain?.progress = focus.progress ?? 0
        timeLabel?.stringValue = statusText
        launcher?.title = launcherTitle
    }

    /// A small note (green playing, grey paused/ducked) + whole minutes left, no unit
    /// (the Control Strip slot fits ~3 characters after the home glyph).
    func stripIndicator() -> NSAttributedString? {
        guard focus.userPlaying else { return nil }
        let color: NSColor = focus.state == .playing || focus.state == .dipping ? .systemGreen : .systemGray
        var t = "♪"
        if let r = focus.remaining { t += r < 60 ? "<1" : "\(Int((r / 60).rounded(.up)))" }
        return NSAttributedString(string: t, attributes: [.foregroundColor: color,
                                                          .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)])
    }

    private var statusText: String {
        var parts: [String] = []
        if let r = focus.remaining { parts.append(FocusTimer.format(r)) }
        switch focus.state {
        case .stopped: parts.append("Stopped")
        case .pausedForMeeting: parts.append("Paused · meeting")
        case .ducked: parts.append("Ducked")
        case .playing, .dipping: if parts.isEmpty { parts.append("Playing") }
        }
        if focus.silent { parts.append("silent") }
        return parts.joined(separator: " · ")
    }

    private var launcherTitle: String {
        guard focus.userPlaying else { return "" }
        return focus.remaining.map { FocusTimer.compact($0) } ?? ""
    }

    private var stateColor: NSColor {
        switch focus.state {
        case .playing, .dipping: return .systemGreen
        case .ducked: return .systemOrange
        case .pausedForMeeting: return .systemYellow
        case .stopped: return .white
        }
    }

    // MARK: Views

    func makeLauncher() -> NSView? {
        // Green waveform (+ minutes left) while playing.
        let b = NSButton(title: launcherTitle,
                         image: BarSymbol.image("waveform", color: focus.userPlaying ? stateColor : .white),
                         target: self, action: #selector(launcherTapped))
        b.imagePosition = .imageLeading
        b.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        b.bezelStyle = .rounded
        launcher = b
        return b
    }

    func makeModeView(flash: String?) -> NSView? {
        let f = focus
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY

        let back = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!,
                            target: self, action: #selector(backTapped))
        back.bezelStyle = .rounded
        row.addArrangedSubview(back)

        let play = NSButton(image: BarSymbol.image(f.userPlaying ? "stop.fill" : "play.fill",
                                                   color: f.userPlaying ? .systemRed : .systemGreen),
                            target: self, action: #selector(playTapped))
        play.bezelStyle = .rounded
        play.widthAnchor.constraint(equalToConstant: 56).isActive = true
        row.addArrangedSubview(play)

        let sounds = NSSegmentedControl(labels: NoiseKind.allCases.map(\.title), trackingMode: .selectOne,
                                        target: self, action: #selector(soundChanged(_:)))
        sounds.selectedSegment = NoiseKind.allCases.firstIndex(of: f.prefs.sound) ?? 0
        row.addArrangedSubview(sounds)

        row.addArrangedSubview(BarSymbol.view("speaker.wave.1.fill", color: .lightGray))
        let slider = TouchSlider(value: f.prefs.volume, width: 130)
        slider.tint = .systemGreen
        slider.onChange = { [weak self] v, final in self?.focus.setVolume(v, final: final, via: "touchbar-slider") }
        row.addArrangedSubview(slider)

        let timers = NSSegmentedControl(labels: ["Off"] + presets.map(String.init), trackingMode: .selectOne,
                                        target: self, action: #selector(timerChanged(_:)))
        if let m = f.timer.minutes {
            timers.selectedSegment = presets.firstIndex(where: { Double($0) == m }).map { $0 + 1 } ?? -1
        } else {
            timers.selectedSegment = 0
        }
        row.addArrangedSubview(timers)

        let bar = DrainBar(progress: f.progress ?? 0, width: 90, tint: stateColor)
        row.addArrangedSubview(bar)
        let label = NSTextField(labelWithString: statusText)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        label.textColor = stateColor
        label.lineBreakMode = .byTruncatingTail
        row.addArrangedSubview(label)
        drain = bar
        timeLabel = label
        return row
    }

    @objc private func backTapped() { host?.exitMode(self, via: "back-button") }
    @objc private func playTapped() { focus.toggle(via: "touchbar") }
    @objc private func launcherTapped() { host?.enterMode(self, via: "sessions-bar-button") }
    @objc private func soundChanged(_ sender: NSSegmentedControl) {
        guard NoiseKind.allCases.indices.contains(sender.selectedSegment) else { return }
        focus.setSound(NoiseKind.allCases[sender.selectedSegment], via: "touchbar")
    }
    @objc private func timerChanged(_ sender: NSSegmentedControl) {
        let i = sender.selectedSegment
        guard i <= 0 || presets.indices.contains(i - 1) else { return }
        focus.setTimer(minutes: i <= 0 ? nil : Double(presets[i - 1]), via: "touchbar")
    }

    // MARK: Menu

    func menuItems() -> [NSMenuItem] {
        let f = focus
        var stateText: String
        switch f.state {
        case .stopped: stateText = "stopped"
        case .playing, .dipping: stateText = "playing \(f.prefs.sound.rawValue)"
        case .ducked: stateText = "ducked (Claude permission request)"
        case .pausedForMeeting: stateText = "paused for meeting"
        }
        if let r = f.remaining { stateText += " · \(FocusTimer.format(r)) left" }
        if f.silent { stateText += " · SILENT debug" }
        var items: [NSMenuItem] = [.label("Focus Sounds — \(stateText)")]
        let hk = f.settings.hotKey.map { "  (\($0.description))" } ?? ""
        items.append(ClosureMenuItem(title: f.userPlaying ? "Stop\(hk)" : "Play\(hk)") { [weak self] in
            self?.focus.toggle(via: "menu")
        })
        items.append(.submenu("Sound", items: NoiseKind.allCases.map { k in
            ClosureMenuItem(title: "\(k.title) noise", state: f.prefs.sound == k ? .on : .off) { [weak self] in
                self?.focus.setSound(k, via: "menu")
            }
        }))
        let timerChoice: Int = f.timer.minutes.map { Int($0) } ?? 0
        let timerItems: [NSMenuItem] = ([0] + presets).map { (m: Int) -> NSMenuItem in
            let title = m == 0 ? "None" : "\(m) minutes"
            let minutes: Double? = m == 0 ? nil : Double(m)
            return ClosureMenuItem(title: title, state: timerChoice == m ? .on : .off) { [weak self] in
                self?.focus.setTimer(minutes: minutes, via: "menu")
            }
        }
        items.append(.submenu("Timer", items: timerItems))
        let percent = Int((f.prefs.volume * 100).rounded())
        items.append(.submenu("Volume (\(percent)%)", items: [10, 25, 50, 75, 100].map { v in
            ClosureMenuItem(title: "\(v)%", state: percent == v ? .on : .off) { [weak self] in
                self?.focus.setVolume(Double(v) / 100, final: true, via: "menu")
            }
        }))
        items.append(ClosureMenuItem(title: "Focus Sounds on Touch Bar", enabled: host?.canPresent ?? false) { [weak self] in
            guard let self else { return }
            self.host?.enterMode(self, via: "menu")
        })
        return items
    }

    // MARK: Debug (--debug only; routed by the host)

    func handleDebug(_ command: SegmentCommand) throws {
        let f = focus
        switch command.name {
        case "play":
            // Never make sound from a test command: only in silent mode.
            guard f.silent else { throw SegmentError.failed("play REFUSED: app not launched with --debug-silent") }
            f.play(via: "debug-focus")
        case "stop":
            f.stop(via: "debug-focus")
        case "sound":
            guard let k = command.text.flatMap(NoiseKind.init(rawValue:)) else { throw SegmentError.invalidArgument("sound \(command.text ?? "nil")") }
            f.setSound(k, via: "debug-focus")
        case "volume":
            guard let v = command.text.flatMap(Double.init) else { throw SegmentError.invalidArgument("volume \(command.text ?? "nil")") }
            f.setVolume(v, final: true, via: "debug-focus")
        case "timer":
            if command.text == "off" {
                f.setTimer(minutes: nil, via: "debug-focus")
            } else if let m = command.text.flatMap(Double.init), m > 0 {
                // A timer starts playback: only in silent mode, unless already playing.
                guard f.silent || f.userPlaying else {
                    throw SegmentError.failed("timer REFUSED: would start audible playback (no --debug-silent)")
                }
                f.setTimer(minutes: m, via: "debug-focus")
            } else {
                throw SegmentError.invalidArgument("timer \(command.text ?? "nil")")
            }
        case "mic":
            switch command.text {
            case "on": f.setMicOverride(true)
            case "off": f.setMicOverride(false)
            case "real": f.setMicOverride(nil)
            default: throw SegmentError.invalidArgument("mic \(command.text ?? "nil")")
            }
        default:
            throw SegmentError.unknownCommand(command.name)
        }
    }

    func snapshot(modeShown: Bool) -> (any Encodable)? {
        focus.snapshot(modeShown: modeShown)
    }
}
