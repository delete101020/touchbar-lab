import AppKit
import TouchBarPrivate

/// System-wide ("system modal") Touch Bar presentation, visible regardless of the
/// frontmost app. Wraps private AppKit/DFRFoundation APIs; every call degrades to a
/// logged no-op if the API is missing on the running OS.
@MainActor
public enum SystemTouchBar {
    /// Which private APIs resolved at runtime.
    public struct Availability: Sendable, CustomStringConvertible {
        public let systemModal: Bool
        public let systemTray: Bool
        public let controlStripPresence: Bool
        public let closeBox: Bool
        public let report: String

        public var isFullyAvailable: Bool { systemModal && systemTray && controlStripPresence }

        public init(systemModal: Bool, systemTray: Bool, controlStripPresence: Bool, closeBox: Bool, report: String) {
            self.systemModal = systemModal
            self.systemTray = systemTray
            self.controlStripPresence = controlStripPresence
            self.closeBox = closeBox
            self.report = report
        }
        public var description: String { report }
    }

    public static var availability: Availability {
        Availability(
            systemModal: TBPCanPresentSystemModal(),
            systemTray: TBPCanUseSystemTray(),
            controlStripPresence: TBPCanSetControlStripPresence(),
            closeBox: TBPCanSetCloseBox(),
            report: TBPAvailabilityReport()
        )
    }

    /// Placement for `present`. `.standard` uses the variant without a placement
    /// argument (bar sits next to the collapsed Control Strip). `.raw(n)` passes `n`
    /// to the placement variant (1 is what MTMR/Pock use to cover the Control Strip).
    public enum Placement: Sendable, Equatable {
        case standard
        case raw(Int64)
    }

    /// Presents `touchBar` system-wide. `trayIdentifier` links the bar to a Control
    /// Strip item (the system shows a close box that returns to it). Returns false
    /// if the API is unavailable.
    @discardableResult
    public static func present(_ touchBar: NSTouchBar,
                               trayIdentifier: NSTouchBarItem.Identifier?,
                               placement: Placement = .standard) -> Bool {
        let p: Int64
        switch placement {
        case .standard: p = -1
        case .raw(let n): p = n
        }
        return TBPPresentSystemModal(touchBar, p, trayIdentifier)
    }

    /// Collapses the bar back into the Control Strip (bar stays registered).
    @discardableResult
    public static func minimize(_ touchBar: NSTouchBar) -> Bool {
        TBPMinimizeSystemModal(touchBar)
    }

    /// Removes the bar entirely.
    @discardableResult
    public static func dismiss(_ touchBar: NSTouchBar) -> Bool {
        TBPDismissSystemModal(touchBar)
    }

    /// Whether the system shows its own close box on a system-modal bar.
    @discardableResult
    public static func setShowsCloseBoxWhenFrontmost(_ shows: Bool) -> Bool {
        TBPSetShowsCloseBoxWhenFrontMost(shows)
    }
}
