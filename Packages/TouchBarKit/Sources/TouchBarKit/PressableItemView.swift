import AppKit

/// A Touch Bar "button" that distinguishes tap from long-press.
///
/// Works from raw direct touches (`allowedTouchTypes = .direct`), which is how the
/// Touch Bar delivers input, so no gesture-recognizer/NSButton tracking interplay.
/// A touch that moves more than `slop` points (e.g. the user is scrolling the
/// surrounding strip) is neither a tap nor a long-press. Mouse clicks are treated as
/// taps (handy when the same view is shown on screen).
///
/// Optional trailing `accessory` (e.g. a chevron): a touch that starts on it (or on
/// the thin divider before it) calls `onAccessoryTap` instead, and never long-presses.
@MainActor
public final class PressableItemView: NSView {
    public var onTap: (() -> Void)?
    public var onLongPress: (() -> Void)?
    public var onAccessoryTap: (() -> Void)?
    public var longPressDuration: TimeInterval = 0.5
    public var slop: CGFloat = 8

    public var backgroundColor: NSColor = NSColor(white: 0.22, alpha: 1) { didSet { updateLayer() } }
    public var highlightColor: NSColor = NSColor(white: 0.4, alpha: 1)
    public var borderColor: NSColor? { didSet { updateLayer() } }

    private let stack = NSStackView()
    private var touchStart: CGFloat?
    private var touchInAccessory = false
    private let accessoryDivider: NSView?
    private var longPressFired = false
    private var pressGeneration = 0
    private var highlighted = false { didSet { updateLayer() } }

    public init(views: [NSView], accessory: NSView? = nil, height: CGFloat = 30) {
        if accessory != nil {
            let d = NSView()
            d.wantsLayer = true
            d.layer?.backgroundColor = NSColor(white: 1, alpha: 0.25).cgColor
            d.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([d.widthAnchor.constraint(equalToConstant: 1),
                                         d.heightAnchor.constraint(equalToConstant: 18)])
            accessoryDivider = d
        } else {
            accessoryDivider = nil
        }
        super.init(frame: .zero)
        wantsLayer = true
        allowedTouchTypes = [.direct]
        translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.spacing = 5
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        views.forEach { stack.addArrangedSubview($0) }
        if let accessory, let accessoryDivider {
            stack.addArrangedSubview(accessoryDivider)
            stack.addArrangedSubview(accessory)
            stack.setCustomSpacing(4, after: accessoryDivider)
        }
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: accessory == nil ? -9 : -5),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: height),
        ])
        updateLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override var wantsUpdateLayer: Bool { true }

    public override func updateLayer() {
        layer?.cornerRadius = 6
        layer?.backgroundColor = (highlighted ? highlightColor : backgroundColor).cgColor
        layer?.borderWidth = borderColor == nil ? 0 : 1.5
        layer?.borderColor = borderColor?.cgColor
    }

    // MARK: Touches (Touch Bar)

    public override func touchesBegan(with event: NSEvent) {
        guard let touch = event.touches(matching: .began, in: self).first else { return }
        begin(at: touch.location(in: self).x)
    }

    public override func touchesMoved(with event: NSEvent) {
        guard let start = touchStart, let touch = event.touches(matching: .moved, in: self).first else { return }
        if abs(touch.location(in: self).x - start) > slop { cancel() }
    }

    public override func touchesEnded(with event: NSEvent) { end() }
    public override func touchesCancelled(with event: NSEvent) { cancel() }

    // MARK: Mouse (on-screen use)

    public override func mouseDown(with event: NSEvent) { begin(at: convert(event.locationInWindow, from: nil).x) }
    public override func mouseUp(with event: NSEvent) { end() }

    // MARK: State machine

    private func isInAccessory(_ x: CGFloat) -> Bool {
        guard onAccessoryTap != nil, let d = accessoryDivider else { return false }
        return x >= convert(d.bounds, from: d).minX - 4
    }

    private func begin(at x: CGFloat) {
        touchStart = x
        longPressFired = false
        highlighted = true
        pressGeneration += 1
        touchInAccessory = isInAccessory(x)
        if touchInAccessory { return }   // no long-press on the accessory
        let generation = pressGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + longPressDuration) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pressGeneration == generation, self.touchStart != nil else { return }
                self.longPressFired = true
                self.highlighted = false
                self.onLongPress?()
            }
        }
    }

    private func end() {
        guard touchStart != nil else { return }
        touchStart = nil
        highlighted = false
        pressGeneration += 1
        if touchInAccessory { onAccessoryTap?(); return }
        if !longPressFired { onTap?() }
    }

    private func cancel() {
        touchStart = nil
        highlighted = false
        pressGeneration += 1
    }

    /// Programmatic activation (tests / debug paths) through the same callbacks.
    public func simulateTap() { onTap?() }
    public func simulateLongPress() { onLongPress?() }
    public func simulateAccessoryTap() { onAccessoryTap?() }
}
