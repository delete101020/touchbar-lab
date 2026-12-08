import AppKit

/// A compact horizontal slider driven by raw direct touches (and the mouse), sized for
/// the Touch Bar. Touching anywhere on the track jumps there; dragging follows the finger.
@MainActor
public final class TouchSlider: NSView {
    /// 0...1
    public var value: Double { didSet { value = max(0, min(1, value)); needsLayout = true } }
    /// Called while dragging (`final == false`) and once on release (`final == true`).
    public var onChange: ((Double, _ final: Bool) -> Void)?
    public var tint: NSColor = .systemBlue { didSet { fill.backgroundColor = tint.cgColor } }

    private let track = CALayer()
    private let fill = CALayer()
    private let knob = CALayer()
    private var tracking = false
    private static let knobSize: CGFloat = 16
    private static let trackHeight: CGFloat = 4

    public init(value: Double, width: CGFloat) {
        self.value = max(0, min(1, value))
        super.init(frame: .zero)
        wantsLayer = true
        allowedTouchTypes = [.direct]
        translatesAutoresizingMaskIntoConstraints = false
        track.backgroundColor = NSColor(white: 0.35, alpha: 1).cgColor
        track.cornerRadius = Self.trackHeight / 2
        fill.backgroundColor = tint.cgColor
        fill.cornerRadius = Self.trackHeight / 2
        knob.backgroundColor = NSColor.white.cgColor
        knob.cornerRadius = Self.knobSize / 2
        for l in [track, fill, knob] { layer?.addSublayer(l) }
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: width),
                                     heightAnchor.constraint(equalToConstant: 30)])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var usable: ClosedRange<CGFloat> {
        let inset = Self.knobSize / 2
        return inset...max(inset, bounds.width - inset)
    }

    public override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let r = usable, y = bounds.midY
        let x = r.lowerBound + CGFloat(value) * (r.upperBound - r.lowerBound)
        track.frame = CGRect(x: r.lowerBound, y: y - Self.trackHeight / 2, width: r.upperBound - r.lowerBound, height: Self.trackHeight)
        fill.frame = CGRect(x: r.lowerBound, y: y - Self.trackHeight / 2, width: x - r.lowerBound, height: Self.trackHeight)
        knob.frame = CGRect(x: x - Self.knobSize / 2, y: y - Self.knobSize / 2, width: Self.knobSize, height: Self.knobSize)
        CATransaction.commit()
    }

    private func set(fromX x: CGFloat, final: Bool) {
        let r = usable
        value = Double((x - r.lowerBound) / max(1, r.upperBound - r.lowerBound))
        layoutSubtreeIfNeeded()
        onChange?(value, final)
    }

    public override func touchesBegan(with event: NSEvent) {
        guard let t = event.touches(matching: .began, in: self).first else { return }
        tracking = true
        set(fromX: t.location(in: self).x, final: false)
    }

    public override func touchesMoved(with event: NSEvent) {
        guard tracking, let t = event.touches(matching: .moved, in: self).first else { return }
        set(fromX: t.location(in: self).x, final: false)
    }

    public override func touchesEnded(with event: NSEvent) {
        guard tracking else { return }
        tracking = false
        if let t = event.touches(matching: .ended, in: self).first { set(fromX: t.location(in: self).x, final: true) }
        else { onChange?(value, true) }
    }

    public override func touchesCancelled(with event: NSEvent) {
        guard tracking else { return }
        tracking = false
        onChange?(value, true)
    }

    public override func mouseDown(with event: NSEvent) { set(fromX: convert(event.locationInWindow, from: nil).x, final: false) }
    public override func mouseDragged(with event: NSEvent) { set(fromX: convert(event.locationInWindow, from: nil).x, final: false) }
    public override func mouseUp(with event: NSEvent) { set(fromX: convert(event.locationInWindow, from: nil).x, final: true) }
}

/// A thin progress bar that drains from full (1) to empty (0).
@MainActor
public final class DrainBar: NSView {
    public var progress: Double { didSet { needsLayout = true } }
    public var tint: NSColor { didSet { fill.backgroundColor = tint.cgColor } }
    private let fill = CALayer()

    public init(progress: Double, width: CGFloat, height: CGFloat = 6, tint: NSColor = .systemGreen) {
        self.progress = progress
        self.tint = tint
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        layer?.backgroundColor = NSColor(white: 0.3, alpha: 1).cgColor
        layer?.cornerRadius = height / 2
        fill.backgroundColor = tint.cgColor
        fill.cornerRadius = height / 2
        layer?.addSublayer(fill)
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: width),
                                     heightAnchor.constraint(equalToConstant: height)])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fill.frame = CGRect(x: 0, y: 0, width: bounds.width * CGFloat(max(0, min(1, progress))), height: bounds.height)
        CATransaction.commit()
    }
}
