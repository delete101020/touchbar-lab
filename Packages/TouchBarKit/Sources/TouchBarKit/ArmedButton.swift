import AppKit

/// A button that ignores taps until `arm(after:)` has elapsed since it was last
/// (re)shown. Guards consequential Touch Bar actions against accidental brushes.
@MainActor
public final class ArmedButton: NSButton {
    public var onArmedTap: (() -> Void)?
    private var armGeneration = 0
    public private(set) var isArmed = false

    public convenience init(title: String, color: NSColor?) {
        self.init(frame: .zero)
        self.title = title
        self.bezelStyle = .rounded
        self.bezelColor = color
        self.target = self
        self.action = #selector(fired)
    }

    /// Disables the button now and enables it after `delay`. Calling again restarts
    /// the countdown (use whenever the content the button acts on changes).
    public func arm(after delay: TimeInterval) {
        armGeneration += 1
        let generation = armGeneration
        isArmed = false
        isEnabled = false
        alphaValue = 0.45
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.armGeneration == generation else { return }
                self.isArmed = true
                self.isEnabled = true
                self.alphaValue = 1
            }
        }
    }

    public func disarm() {
        armGeneration += 1
        isArmed = false
        isEnabled = false
        alphaValue = 0.45
    }

    @objc private func fired() {
        guard isArmed else { return }
        onArmedTap?()
    }
}
