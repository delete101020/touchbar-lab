import Foundation

/// Read-only clipboard state for the debug `status` reply. Contains kinds and
/// lengths only; previews are included solely when the app watches a private
/// debug pasteboard (fake test content), never for the real clipboard.
public struct ClipSnapshot: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public var slot: String
        public var kind: String
        public var length: Int
        public var preview: String?
        public init(slot: String, kind: String, length: Int, preview: String?) {
            self.slot = slot; self.kind = kind; self.length = length; self.preview = preview
        }
    }
    public var mode: String                 // "general" | "debug-private"
    public var recent: [Item]
    public var pins: [Item]
    /// Which slot the watched pasteboard currently holds (nil = none of ours).
    public var pasteboardSlot: String?
    public var pasteboardKind: String?
    public var pasteboardLength: Int?
    public var accessibilityTrusted: Bool
    public var keystrokeSynthesisAllowed: Bool
    public var clipboardModeShown: Bool
    public var lastAction: String?

    public init(mode: String, recent: [Item], pins: [Item], pasteboardSlot: String?, pasteboardKind: String?,
                pasteboardLength: Int?, accessibilityTrusted: Bool, keystrokeSynthesisAllowed: Bool,
                clipboardModeShown: Bool, lastAction: String?) {
        self.mode = mode; self.recent = recent; self.pins = pins; self.pasteboardSlot = pasteboardSlot
        self.pasteboardKind = pasteboardKind; self.pasteboardLength = pasteboardLength
        self.accessibilityTrusted = accessibilityTrusted
        self.keystrokeSynthesisAllowed = keystrokeSynthesisAllowed
        self.clipboardModeShown = clipboardModeShown; self.lastAction = lastAction
    }

    public static func items(_ entries: [ClipEntry], prefix: String, includePreview: Bool) -> [Item] {
        entries.enumerated().map { i, e in
            Item(slot: "\(prefix)\(i)", kind: e.content.kind.name, length: e.content.length,
                 preview: includePreview ? e.preview : nil)
        }
    }
}
