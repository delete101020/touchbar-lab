import AppKit

/// SF Symbols coloured for the Touch Bar. The palette colour is baked into the image:
/// the Touch Bar ignores `contentTintColor` on these views.
@MainActor
public enum BarSymbol {
    /// A small symbol (13 pt, semibold) in an image view that hugs its content.
    public static func view(_ name: String, color: NSColor = .white) -> NSView {
        let iv = NSImageView()
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        iv.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        iv.contentTintColor = color
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.setContentHuggingPriority(.required, for: .horizontal)
        return iv
    }

    /// A button-sized symbol image (15 pt, semibold).
    public static func image(_ name: String, color: NSColor) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(config)!
    }
}
