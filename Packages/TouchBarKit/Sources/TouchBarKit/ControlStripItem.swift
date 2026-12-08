import AppKit
import TouchBarPrivate

/// A persistent item in the Control Strip (the right-hand section of the Touch Bar),
/// backed by a single NSButton. Tapping it calls `onTap`.
@MainActor
public final class ControlStripItem: NSObject {
    public let identifier: NSTouchBarItem.Identifier
    public let item: NSCustomTouchBarItem
    public let button: NSButton
    public var onTap: (() -> Void)?
    public private(set) var isInstalled = false

    public init(identifier: NSTouchBarItem.Identifier, title: String = "") {
        self.identifier = identifier
        self.item = NSCustomTouchBarItem(identifier: identifier)
        self.button = NSButton(title: title, target: nil, action: nil)
        super.init()
        button.target = self
        button.action = #selector(tapped)
        button.bezelStyle = .rounded
        item.view = button
    }

    @objc private func tapped() { onTap?() }

    /// Sets the button's title (plain or attributed).
    public func setTitle(_ title: NSAttributedString) {
        button.attributedTitle = title
    }

    /// Registers the item as a system tray item and makes it visible in the Control
    /// Strip. Returns false if the private APIs are unavailable.
    @discardableResult
    public func install() -> Bool {
        guard TBPAddSystemTrayItem(item) else { return false }
        isInstalled = true
        return TBPSetControlStripPresence(identifier, true)
    }

    /// Re-marks the item as present. Presenting/minimizing a system-modal bar
    /// (notably with a non-standard placement) can drop the item from the Control
    /// Strip; call this afterwards.
    @discardableResult
    public func reassertPresence() -> Bool {
        guard isInstalled else { return false }
        return TBPSetControlStripPresence(identifier, true)
    }

    public func uninstall() {
        guard isInstalled else { return }
        TBPSetControlStripPresence(identifier, false)
        TBPRemoveSystemTrayItem(item)
        isInstalled = false
    }
}
