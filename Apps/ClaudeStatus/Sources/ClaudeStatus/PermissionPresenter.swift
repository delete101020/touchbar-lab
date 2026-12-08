import AppKit
import ClaudeStatusCore
import TouchBarKit

/// The pending permission request on the bar (Allow / Deny / Terminal).
///
/// NOT a segment: the app hands it to `BarHost` as its pre-emptor, so it is always in front
/// of every segment's mode, and no segment can reach it. The rendering, the arming delay
/// and every answer path are the code that used to live in TouchBarController, unchanged.
@MainActor
final class PermissionPresenter: NSObject, BarPreemptor {
    /// Delay before Allow/Deny accept taps after (re)appearing. Config may raise it; the
    /// setter clamps, so nothing can bring it below `AppSettings.armDelayFloor` (0.4 s).
    var armDelay: TimeInterval {
        get { _armDelay }
        set { _armDelay = AppSettings.effectiveArmDelay(newValue) }
    }
    private var _armDelay = AppSettings.armDelayFloor

    private let model: AppModel
    /// Id of the permission currently on screen (re-arm buttons when it changes).
    private var shownPermissionId: String?
    private var shownQueued = 0
    private var allowButton: ArmedButton?
    private var denyButton: ArmedButton?

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    // MARK: BarPreemptor

    var isActive: Bool { !model.store.permissions.isEmpty }
    let name = "permission request"
    /// A permission prompt covers the Control Strip too (placement 1, as MTMR/Pock do) so
    /// the summary and Allow/Deny fit on the 1085 pt bar.
    var placement: SystemTouchBar.Placement { .raw(1) }

    func render(into item: NSCustomTouchBarItem) {
        guard let req = model.store.permissions.first else { return }
        let queued = model.store.permissions.count - 1
        // Only rebuild (and re-arm) when what the buttons act on changes, so
        // unrelated session events don't keep disabling Allow/Deny.
        if shownPermissionId == req.id && shownQueued == queued && allowButton != nil { return }
        item.view = permissionView(req, queued: queued)
        shownPermissionId = req.id
        shownQueued = queued
        allowButton?.arm(after: armDelay)
        denyButton?.arm(after: armDelay)
    }

    func didYield() {
        allowButton = nil
        denyButton = nil
    }

    func resolvedSinceShown() -> Bool {
        if model.store.permissions.isEmpty && shownPermissionId != nil {
            shownPermissionId = nil
            return true
        }
        return false
    }

    // MARK: View and answers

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
