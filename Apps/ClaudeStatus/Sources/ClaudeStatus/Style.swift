import AppKit
import ClaudeStatusCore

@MainActor
enum Style {
    /// Per-profile accent colours. Index 0 = default profile.
    static let profilePalette: [NSColor] = [
        .systemGray, .systemPurple, .systemTeal, .systemPink, .systemYellow, .systemIndigo, .systemMint, .systemBrown,
    ]

    static func color(for profile: Profile) -> NSColor {
        profilePalette[profile.colorIndex(paletteSize: profilePalette.count)]
    }

    static func color(for state: SessionState) -> NSColor {
        switch state {
        case .ready: return .systemGray
        case .working: return .systemBlue
        case .waiting: return .systemOrange
        case .permission: return .systemRed
        case .done: return .systemGreen
        }
    }

    static func color(for aggregate: AggregateState) -> NSColor {
        switch aggregate {
        case .none, .idle: return .systemGray
        case .working: return .systemBlue
        case .attention: return .systemOrange
        }
    }

    static func glyph(for aggregate: AggregateState) -> String {
        switch aggregate {
        case .none: return "○"
        case .idle: return "●"
        case .working: return "●"
        case .attention: return "▲"
        }
    }

    static let pillFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let badgeFont = NSFont.systemFont(ofSize: 11, weight: .bold)
}
