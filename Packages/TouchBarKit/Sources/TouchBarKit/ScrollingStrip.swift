import AppKit

/// A horizontally scrollable row of views sized for the Touch Bar (30 pt tall).
@MainActor
public enum ScrollingStrip {
    /// - Parameters:
    ///   - minWidth / maxWidth: bounds for the visible width; the strip hugs its
    ///     content up to `maxWidth` and scrolls beyond it.
    public static func make(_ views: [NSView], spacing: CGFloat = 6,
                            minWidth: CGFloat = 0, maxWidth: CGFloat? = nil) -> NSScrollView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.spacing = spacing
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        scroll.documentView = row
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            row.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroll.contentView.bottomAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 30),
        ])
        if minWidth > 0 {
            scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth).isActive = true
        }
        // Hug the content when it is narrower than maxWidth.
        let hug = scroll.widthAnchor.constraint(equalTo: row.widthAnchor)
        hug.priority = .defaultHigh
        hug.isActive = true
        if let maxWidth {
            scroll.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth).isActive = true
        }
        scroll.setContentHuggingPriority(.defaultLow, for: .horizontal)
        scroll.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return scroll
    }
}
