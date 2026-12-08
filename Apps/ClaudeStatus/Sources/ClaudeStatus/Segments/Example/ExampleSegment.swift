import AppKit
import TouchBarKit

/// A tiny counter, as a template for new segments (see docs/adding-a-segment.md).
/// Test/debug only: it exists only with `--debug --debug-example`.
///
/// Shows every hook a segment can use: a launcher on the home bar, a full-bar mode with a
/// flash, a Control Strip sign, a menu section, a debug command and a status slice.
@MainActor
final class ExampleSegment: NSObject, BarSegment {
    let id = "example"
    var hasMode: Bool { true }

    private weak var host: SegmentHost?
    private(set) var count = 0

    /// nil (not registered) unless the app runs with `--debug --debug-example`.
    static func make(_ env: SegmentEnvironment) -> ExampleSegment? {
        guard env.flag("--debug-example") else { return nil }
        guard env.debug else {
            log("--debug-example ignored: it requires --debug")
            return nil
        }
        return ExampleSegment()
    }

    func attach(to host: SegmentHost) { self.host = host }

    // Home bar button: opens the mode.
    func makeLauncher() -> NSView? {
        let b = NSButton(title: "Ex \(count)", target: self, action: #selector(launcherTapped))
        b.bezelStyle = .rounded
        return b
    }

    // Full-bar mode: back, the count, "+1". `flash` is set while the host shows a message.
    func makeModeView(flash: String?) -> NSView? {
        let back = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!,
                            target: self, action: #selector(backTapped))
        back.bezelStyle = .rounded
        let label = NSTextField(labelWithString: flash ?? "Example count: \(count)")
        label.textColor = flash == nil ? .white : .systemGreen
        let plus = NSButton(title: "+1", target: self, action: #selector(plusTapped))
        plus.bezelStyle = .rounded
        let row = NSStackView(views: [back, label, plus])
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }

    // Control Strip: a short sign once the counter moved (keep it to ~3 characters).
    func stripIndicator() -> NSAttributedString? {
        count == 0 ? nil : NSAttributedString(string: "e\(count)", attributes: [.foregroundColor: NSColor.systemPurple])
    }

    func menuItems() -> [NSMenuItem] {
        [.label("Example — count \(count)"),
         ClosureMenuItem(title: "Example on Touch Bar", enabled: host?.canPresent ?? false) { [weak self] in
             guard let self else { return }
             self.host?.enterMode(self, via: "menu")
         }]
    }

    // Debug commands (the host handles "show" / "hide"): `bump [n]`, `reset`.
    func handleDebug(_ command: SegmentCommand) throws {
        switch command.name {
        case "bump":
            guard let n = Int(command.text ?? "1") else { throw SegmentError.invalidArgument("bump \(command.text ?? "")") }
            bump(by: n)
        case "reset":
            count = 0
            host?.refreshContent()
        default:
            throw SegmentError.unknownCommand(command.name)
        }
    }

    struct Snapshot: Encodable {
        let count: Int
        let modeShown: Bool
    }

    func snapshot(modeShown: Bool) -> (any Encodable)? {
        Snapshot(count: count, modeShown: modeShown)
    }

    private func bump(by n: Int) {
        count += n
        host?.log("example: count \(count)")
        host?.refreshContent()
        if host?.isModeActive(self) == true { host?.flash("Bumped to \(count)", in: self, thenExit: false) }
    }

    @objc private func launcherTapped() { host?.enterMode(self, via: "launcher") }
    @objc private func backTapped() { host?.exitMode(self, via: "back-button") }
    @objc private func plusTapped() { bump(by: 1) }
}
