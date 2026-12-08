import AppKit
import ClaudeStatusCore
import TouchBarKit

/// The home segment: one pill per Claude Code session, and the start of the Control Strip
/// indicator (aggregate glyph + count).
@MainActor
final class SessionsSegment: HomeSegment {
    let id = "sessions"
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
    }

    func homeStripIndicator(compact: Bool) -> NSAttributedString {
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
        // while another segment shows its sign the session count gives way to it; the glyph's
        // colour still carries the aggregate state, and the home bar has the details.
        if count > 0 && !compact {
            s.append(NSAttributedString(string: " \(count)", attributes: [.foregroundColor: NSColor.white,
                                                                         .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)]))
        }
        return s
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

    func makeHomeContent() -> NSView {
        let store = model.store
        let sessions = store.orderedSessions
        let profiles = Set(sessions.map(\.key.profile))
        // Show the profile on each pill when more than one profile is live or the only one isn't default.
        let showProfile = profiles.count > 1 || profiles.contains { !$0.isDefault }

        if sessions.isEmpty {
            let l = NSTextField(labelWithString: "No Claude Code sessions")
            l.textColor = .secondaryLabelColor
            return l
        }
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
        return scroll
    }
}
