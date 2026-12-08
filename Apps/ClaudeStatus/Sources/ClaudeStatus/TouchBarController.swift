import AppKit
import ClaudeStatusCore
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

    init(model: AppModel) {
        self.model = model
        self.strip = ControlStripItem(identifier: TouchBarController.stripIdentifier, title: "○")
        super.init()
        bar.templateItems = [mainItem]
        bar.defaultItemIdentifiers = [TouchBarController.mainIdentifier]
        strip.onTap = { [weak self] in self?.show(auto: false) }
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
        model.store.permissions.isEmpty ? .standard : Self.permissionPlacement
    }

    func show(auto: Bool) {
        if !isPresented { autoPresented = auto }
        rebuild()
        let placement = desiredPlacement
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
        if count > 0 {
            s.append(NSAttributedString(string: " \(count)", attributes: [.foregroundColor: NSColor.white,
                                                                         .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)]))
        }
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
        } else {
            allowButton = nil
            denyButton = nil
            mainItem.view = sessionsView()
        }
    }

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
