import AppKit
import Testing
@testable import TouchBarKit

// MARK: Fakes

@MainActor
private final class FakePresenter: BarPresenting {
    var presented: [SystemTouchBar.Placement] = []
    var minimized = 0
    func present(_ bar: NSTouchBar, trayIdentifier: NSTouchBarItem.Identifier, placement: SystemTouchBar.Placement) -> Bool {
        presented.append(placement)
        return true
    }
    func minimize(_ bar: NSTouchBar) { minimized += 1 }
    func dismiss(_ bar: NSTouchBar) {}
    func setShowsCloseBoxWhenFrontmost(_ shows: Bool) {}
}

@MainActor
private final class FakeStrip: StripPresenting {
    var onTap: (() -> Void)?
    var titles: [String] = []
    func install() -> Bool { true }
    func reassertPresence() -> Bool { true }
    func uninstall() {}
    func setTitle(_ title: NSAttributedString) { titles.append(title.string) }
}

/// Runs scheduled blocks only when the test says so.
@MainActor
private final class ManualClock {
    var pending: [(TimeInterval, @MainActor () -> Void)] = []
    func fireAll() {
        let p = pending
        pending = []
        for (_, b) in p { b() }
    }
}

/// Every view the fakes build is tagged with a marker so tests can see what is on the bar.
private final class Marker: NSView {
    let name: String
    init(_ name: String) { self.name = name; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
private final class FakeHome: HomeSegment {
    let id = "sessions"   // reserved for other segments, fine for the home one
    func makeHomeContent() -> NSView { Marker("home") }
    func homeStripIndicator(compact: Bool) -> NSAttributedString { NSAttributedString(string: compact ? "H" : "H3") }
}

@MainActor
private final class FakeSegment: BarSegment {
    let id: String
    var hasMode: Bool { true }
    var drawsMode = true
    var strip: String?
    var lastFlash: String?
    var began = 0, ended = 0
    var received: [SegmentCommand] = []
    var throwing: Error?
    weak var host: SegmentHost?

    init(_ id: String) { self.id = id }
    func attach(to host: SegmentHost) { self.host = host }
    func makeLauncher() -> NSView? { Marker("launcher-\(id)") }
    func makeModeView(flash: String?) -> NSView? {
        lastFlash = flash
        return drawsMode ? Marker("mode-\(id)\(flash.map { ":" + $0 } ?? "")") : nil
    }
    func modeDidBegin() { began += 1 }
    func modeDidEnd() { ended += 1 }
    func stripIndicator() -> NSAttributedString? { strip.map { NSAttributedString(string: $0) } }
    func handleDebug(_ command: SegmentCommand) throws {
        received.append(command)
        if let throwing { throw throwing }
    }
    func snapshot(modeShown: Bool) -> (any Encodable)? { ["modeShown": modeShown] }
}

@MainActor
private final class FakePermission: BarPreemptor {
    var isActive = false
    var shown = false
    let name = "permission request"
    var placement: SystemTouchBar.Placement { .raw(1) }
    func render(into item: NSCustomTouchBarItem) {
        item.view = Marker("permission")
        shown = true
    }
    func didYield() {}
    func resolvedSinceShown() -> Bool {
        if !isActive && shown { shown = false; return true }
        return false
    }
}

private struct Boom: Error {}

private func failure(_ r: Result<Void, SegmentError>) -> SegmentError? {
    if case .failure(let e) = r { return e }
    return nil
}

@MainActor
private struct Rig {
    let host: BarHost
    let presenter = FakePresenter()
    let strip = FakeStrip()
    let clock = ManualClock()
    let permission = FakePermission()
    let a = FakeSegment("alpha")
    let b = FakeSegment("beta")
    var logs: [String] { logBox.lines }
    private let logBox = LogBox()

    final class LogBox { var lines: [String] = [] }

    init() {
        let clock = self.clock, box = logBox
        host = BarHost(stripIdentifier: .init("test.strip"), mainIdentifier: .init("test.main"),
                       strip: strip, home: FakeHome(), presenter: presenter,
                       availability: .init(systemModal: true, systemTray: true, controlStripPresence: true,
                                           closeBox: true, report: "test"),
                       reservedIds: ["sessions", "debug"],
                       scheduler: { delay, block in clock.pending.append((delay, block)) },
                       log: { box.lines.append($0) })
        host.preemptor = permission
        host.register(a)
        host.register(b)
        host.install()
    }

    /// What is on the bar: the marker's name, or the names of a home row's markers.
    var onBar: String {
        guard let v = host.currentView else { return "nil" }
        if let m = v as? Marker { return m.name }
        if let s = v as? NSStackView { return s.arrangedSubviews.compactMap { ($0 as? Marker)?.name }.joined(separator: ",") }
        return "?"
    }
}

// MARK: Tests

@MainActor
@Suite struct BarHostTests {
    @Test func homeBarHasLaunchersInOrderThenHomeContent() {
        let r = Rig()
        r.host.show(auto: false)
        #expect(r.onBar == "launcher-alpha,launcher-beta,home")
        #expect(r.presenter.presented.last == .standard)
    }

    @Test func permissionPreemptsAnyMode() {
        let r = Rig()
        r.host.enterMode(r.a, via: "test")
        #expect(r.onBar == "mode-alpha")
        #expect(r.presenter.presented.last == .raw(1))

        r.permission.isActive = true
        r.host.preemptionArrived()
        #expect(r.onBar == "permission")

        // Nothing a segment does brings its view back in front of the permission.
        r.host.enterMode(r.b, via: "test")
        #expect(r.onBar == "permission")
        r.host.refreshMode(r.b)
        r.host.refreshContent()
        r.host.flash("hi", in: r.b, thenExit: false)
        #expect(r.onBar == "permission")
        _ = r.host.routeDebug(segment: "beta", SegmentCommand(name: "show"))
        #expect(r.onBar == "permission")
        r.host.exitMode(r.b, via: "test")
        #expect(r.onBar == "permission")

        // Resolved: the bar returns to what is below (beta's mode was left meanwhile: home).
        r.permission.isActive = false
        r.host.refresh()
        #expect(r.onBar == "launcher-alpha,launcher-beta,home")
    }

    @Test func permissionResolvedReturnsToTheActiveMode() {
        let r = Rig()
        r.host.enterMode(r.a, via: "test")
        r.permission.isActive = true
        r.host.preemptionArrived()
        #expect(r.onBar == "permission")
        r.permission.isActive = false
        r.host.refresh()
        #expect(r.onBar == "mode-alpha")
        #expect(r.host.isPresented)   // entered explicitly: not auto-hidden
    }

    @Test func autoPresentedPermissionHidesWhenResolved() {
        let r = Rig()
        r.permission.isActive = true
        r.host.preemptionArrived()
        #expect(r.host.isPresented && r.host.autoPresented)
        r.permission.isActive = false
        r.host.refresh()
        #expect(!r.host.isPresented)
    }

    @Test func exitReturnsToCollapsedOrHome() {
        // Collapsed before: back to collapsed.
        let r = Rig()
        r.host.enterMode(r.a, via: "test")
        r.host.exitMode(r.a, via: "test")
        #expect(!r.host.isPresented)
        #expect(r.a.ended == 1)

        // Home presented before: back to home, even after switching modes in between.
        let s = Rig()
        s.host.show(auto: false)
        s.host.enterMode(s.a, via: "test")
        s.host.enterMode(s.b, via: "test")
        #expect(s.onBar == "mode-beta")
        #expect(s.a.ended == 1)
        s.host.exitMode(s.b, via: "test")
        #expect(s.host.isPresented)
        #expect(s.onBar == "launcher-alpha,launcher-beta,home")
    }

    @Test func switchingModesKeepsTheFirstBase() {
        let r = Rig()
        r.host.enterMode(r.a, via: "test")   // base: collapsed
        r.host.enterMode(r.b, via: "test")
        r.host.exitMode(r.b, via: "test")
        #expect(!r.host.isPresented)
    }

    @Test func exitOfAnInactiveModeIsIgnored() {
        let r = Rig()
        r.host.enterMode(r.a, via: "test")
        r.host.exitMode(r.b, via: "test")
        #expect(r.onBar == "mode-alpha")
        #expect(r.b.ended == 0)
    }

    @Test func flashShowsThenClears() {
        let r = Rig()
        r.host.enterMode(r.a, via: "test")
        r.host.flash("Copied", in: r.a, thenExit: false)
        #expect(r.onBar == "mode-alpha:Copied")
        #expect(r.clock.pending.first?.0 == BarHost.flashSeconds)
        r.clock.fireAll()
        #expect(r.onBar == "mode-alpha")
        #expect(r.host.isPresented)
    }

    @Test func flashThenExitLeavesTheMode() {
        let r = Rig()
        r.host.enterMode(r.a, via: "test")
        r.host.flash("Copied", in: r.a, thenExit: true)
        r.clock.fireAll()
        #expect(r.host.activeModeId == nil)
        #expect(!r.host.isPresented)
        #expect(r.logs.contains { $0.contains("alpha mode OFF via after-flash") })
    }

    @Test func flashTimerIsCancelledByAModeChange() {
        let r = Rig()
        r.host.show(auto: false)
        r.host.enterMode(r.a, via: "test")
        r.host.flash("Copied", in: r.a, thenExit: true)
        r.host.enterMode(r.b, via: "test")     // mode change
        #expect(r.host.flashText == nil)
        r.clock.fireAll()                       // the stale timer must do nothing
        #expect(r.host.activeModeId == "beta")
        #expect(r.onBar == "mode-beta")

        // Exit and re-entry cancel too.
        r.host.flash("x", in: r.b, thenExit: true)
        r.host.exitMode(r.b, via: "test")
        r.host.enterMode(r.a, via: "test")
        r.clock.fireAll()
        #expect(r.host.activeModeId == "alpha")
    }

    @Test func flashIsOnlyShownToItsOwner() {
        let r = Rig()
        r.host.enterMode(r.a, via: "test")
        r.host.flash("for beta", in: r.b, thenExit: false)
        #expect(r.onBar == "mode-alpha")
    }

    @Test func stripTapGoesHome() {
        let r = Rig()
        r.host.enterMode(r.a, via: "test")
        r.host.flash("x", in: r.a, thenExit: true)
        r.strip.onTap?()
        #expect(r.host.activeModeId == nil)
        #expect(r.onBar == "launcher-alpha,launcher-beta,home")
        r.clock.fireAll()
        #expect(r.host.isPresented)
    }

    @Test func stripIndicatorIsCompactWhenSegmentsContribute() {
        let r = Rig()
        #expect(r.strip.titles.last == "H3")
        r.b.strip = "♪5"
        r.host.refreshStrip()
        #expect(r.strip.titles.last == "H♪5")
        let n = r.strip.titles.count
        r.host.refreshStrip()               // unchanged: not re-sent
        #expect(r.strip.titles.count == n)
    }

    @Test func debugIsRoutedBySegmentId() {
        let r = Rig()
        let cmd = SegmentCommand(name: "tap", target: "r0", text: "t", args: ["k": "v"])
        #expect((try? r.host.routeDebug(segment: "beta", cmd).get()) != nil)
        #expect(r.b.received == [cmd])
        #expect(r.a.received.isEmpty)

        // show / hide are the host's: they toggle the mode, the segment never sees them.
        _ = r.host.routeDebug(segment: "alpha", SegmentCommand(name: "show"))
        #expect(r.host.activeModeId == "alpha")
        _ = r.host.routeDebug(segment: "alpha", SegmentCommand(name: "hide"))
        #expect(r.host.activeModeId == nil)
        #expect(r.a.received.isEmpty)
    }

    @Test func unknownSegmentIdLeavesTheBarAlone() {
        let r = Rig()
        r.host.enterMode(r.a, via: "test")
        let result = r.host.routeDebug(segment: "nope", SegmentCommand(name: "show"))
        #expect(failure(result) == .unknownSegment("nope"))
        #expect(r.onBar == "mode-alpha")
        #expect(r.host.isPresented)
    }

    @Test func throwingSegmentLeavesTheBarAlone() {
        let r = Rig()
        r.host.enterMode(r.a, via: "test")
        r.b.throwing = Boom()
        let result = r.host.routeDebug(segment: "beta", SegmentCommand(name: "explode"))
        if case .failure(.failed) = result {} else { Issue.record("expected .failed, got \(result)") }
        r.b.throwing = SegmentError.unknownCommand("zap")
        #expect(failure(r.host.routeDebug(segment: "beta", SegmentCommand(name: "zap"))) == .unknownCommand("zap"))
        #expect(r.onBar == "mode-alpha")
        #expect(r.host.activeModeId == "alpha")
    }

    @Test func segmentWithoutAModeViewFallsBackToHome() {
        let r = Rig()
        r.a.drawsMode = false
        r.host.show(auto: false)
        r.host.enterMode(r.a, via: "test")
        #expect(r.onBar == "launcher-alpha,launcher-beta,home")
        #expect(r.host.activeModeId == nil)
    }

    @Test func registrationRejectsBadIds() {
        let r = Rig()
        #expect(!r.logs.contains { $0.contains("REFUSED") })   // the home segment may use a reserved id
        #expect(!r.host.register(FakeSegment("alpha")))      // duplicate
        #expect(!r.host.register(FakeSegment("sessions")))   // reserved
        #expect(!r.host.register(FakeSegment("Bad Id")))     // malformed
        #expect(!r.host.register(FakeSegment("")))
        #expect(r.host.register(FakeSegment("gamma-2")))
        #expect(r.host.segments.map(\.id) == ["sessions", "alpha", "beta", "gamma-2"])
    }

    @Test func snapshotsAreKeyedById() {
        let r = Rig()
        r.host.enterMode(r.b, via: "test")
        let snaps = r.host.snapshots()
        #expect(snaps.map(\.id) == ["alpha", "beta"])
        #expect((snaps[1].value as? [String: Bool]) == ["modeShown": true])
    }
}
