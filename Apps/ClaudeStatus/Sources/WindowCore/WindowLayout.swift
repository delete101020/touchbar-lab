import CoreGraphics
import Foundation

/// What a button on the windows bar does to the focused window.
public enum WindowAction: String, CaseIterable, Sendable, Codable {
    case leftHalf = "left"
    case rightHalf = "right"
    case maximize
    case center
    case topLeft = "top-left"
    case topRight = "top-right"
    case bottomLeft = "bottom-left"
    case bottomRight = "bottom-right"
    case nextDisplay = "next-display"
    /// Undo the last move of this window (not geometry: the controller keeps the history).
    case restore

    public var title: String {
        switch self {
        case .leftHalf: return "Left half"
        case .rightHalf: return "Right half"
        case .maximize: return "Maximize"
        case .center: return "Centre"
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        case .nextDisplay: return "Next display"
        case .restore: return "Restore"
        }
    }

    /// The buttons to offer, in bar order. "Next display" only with more than one screen.
    public static func offered(screenCount: Int) -> [WindowAction] {
        allCases.filter { $0 != .nextDisplay || screenCount > 1 }
    }
}

/// One display, in AppKit (Cocoa) coordinates: origin at the bottom-left of the primary
/// screen, y grows upwards. Exactly `NSScreen.frame` / `NSScreen.visibleFrame`.
public struct ScreenInfo: Equatable, Sendable {
    public var frame: CGRect
    /// Without the menu bar and the Dock.
    public var visibleFrame: CGRect

    public init(frame: CGRect, visibleFrame: CGRect) {
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

/// Conversions between the two global coordinate spaces.
///
/// - Cocoa (`NSScreen`, `NSWindow`): origin bottom-left of the primary screen, y up.
/// - Accessibility / Quartz (`kAXPositionAttribute`, `CGWindowList`): origin top-left of
///   the primary screen, y down; the position is the window's top-left corner.
///
/// Both share x, and the primary screen (the one whose Cocoa frame starts at 0,0, i.e. the
/// one with the menu bar) anchors y. The flip is its own inverse.
public enum Coordinates {
    /// The primary screen's height, the pivot of the flip. Falls back to the first screen.
    public static func primaryHeight(_ screens: [ScreenInfo]) -> CGFloat? {
        (screens.first { $0.frame.origin == .zero } ?? screens.first)?.frame.height
    }

    /// AX rect (top-left origin) -> Cocoa rect (bottom-left origin), or back.
    public static func flip(_ r: CGRect, primaryHeight h: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }
}

/// The pure geometry of window snapping. All inputs and outputs of `target` are AX rects
/// (what the Accessibility API reads and writes); screens are given as `NSScreen` reports them.
public enum WindowLayout {
    /// The screen a window is on: the one it overlaps most, else the one nearest its centre.
    /// Returns an index into `screens`.
    public static func screenIndex(forCocoaRect r: CGRect, in screens: [ScreenInfo]) -> Int? {
        guard !screens.isEmpty else { return nil }
        var best: (i: Int, area: CGFloat) = (-1, 0)
        for (i, s) in screens.enumerated() {
            let x = s.frame.intersection(r)
            let area = x.isNull ? 0 : x.width * x.height
            if area > best.area { best = (i, area) }
        }
        if best.i >= 0 { return best.i }
        let c = CGPoint(x: r.midX, y: r.midY)
        return screens.indices.min { distance(c, screens[$0].frame) < distance(c, screens[$1].frame) }
    }

    /// Screens in a stable left-to-right (then bottom-to-top) order, for "next display".
    /// `NSScreen.screens` puts the key screen first, which changes with focus.
    public static func displayOrder(_ screens: [ScreenInfo]) -> [Int] {
        screens.indices.sorted {
            let a = screens[$0].frame, b = screens[$1].frame
            return a.minX != b.minX ? a.minX < b.minX : a.minY < b.minY
        }
    }

    /// The area windows are laid out in: the visible frame minus the outer gap, never empty.
    public static func area(_ visible: CGRect, gap: CGFloat) -> CGRect {
        let g = max(0, min(gap, (min(visible.width, visible.height) - 1) / 2))
        return visible.insetBy(dx: g, dy: g)
    }

    /// The target rect (AX coordinates) for `action`, or nil when there is nothing to do it
    /// on (no screens, `restore`, `nextDisplay` with a single screen).
    ///
    /// - window: the window's current AX frame (position = top-left corner).
    /// - gap: points between the windows and the screen edges, and between two tiles.
    public static func target(_ action: WindowAction, window: CGRect, screens: [ScreenInfo],
                              gap: CGFloat = 0) -> CGRect? {
        guard let h = Coordinates.primaryHeight(screens) else { return nil }
        let cocoa = Coordinates.flip(window, primaryHeight: h)
        guard let si = screenIndex(forCocoaRect: cocoa, in: screens) else { return nil }
        let a = area(screens[si].visibleFrame, gap: gap)
        let g = max(0, gap)
        let out: CGRect
        switch action {
        case .restore:
            return nil
        case .maximize:
            out = a
        case .leftHalf, .rightHalf:
            let (l, r) = split(a.minX, a.width, gap: g)
            let x = action == .leftHalf ? l : r
            out = CGRect(x: x.start, y: a.minY, width: x.length, height: a.height)
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let (l, r) = split(a.minX, a.width, gap: g)
            let (bottom, top) = split(a.minY, a.height, gap: g)   // Cocoa: y up
            let x = (action == .topLeft || action == .bottomLeft) ? l : r
            let y = (action == .topLeft || action == .topRight) ? top : bottom
            out = CGRect(x: x.start, y: y.start, width: x.length, height: y.length)
        case .center:
            let w = min(cocoa.width, a.width), hh = min(cocoa.height, a.height)
            out = CGRect(x: (a.midX - w / 2).rounded(), y: (a.midY - hh / 2).rounded(), width: w, height: hh)
        case .nextDisplay:
            let order = displayOrder(screens)
            guard order.count > 1, let pos = order.firstIndex(of: si) else { return nil }
            let dest = area(screens[order[(pos + 1) % order.count]].visibleFrame, gap: gap)
            out = carry(cocoa, from: a, to: dest)
        }
        return Coordinates.flip(out.integralWithin, primaryHeight: h)
    }

    /// Moves `r` from area `src` to area `dst` keeping its relative place and size (so a
    /// left half stays a left half), clamped to fit.
    static func carry(_ r: CGRect, from src: CGRect, to dst: CGRect) -> CGRect {
        let sx = src.width > 0 ? dst.width / src.width : 1
        let sy = src.height > 0 ? dst.height / src.height : 1
        let w = min(dst.width, (r.width * sx).rounded())
        let h = min(dst.height, (r.height * sy).rounded())
        var x = dst.minX + ((r.minX - src.minX) * sx).rounded()
        var y = dst.minY + ((r.minY - src.minY) * sy).rounded()
        x = min(max(x, dst.minX), dst.maxX - w)
        y = min(max(y, dst.minY), dst.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Splits a span into two whole-point halves with `gap` between them; together they
    /// fill the span exactly (the second half takes the odd point).
    static func split(_ start: CGFloat, _ length: CGFloat, gap: CGFloat)
        -> (first: (start: CGFloat, length: CGFloat), second: (start: CGFloat, length: CGFloat)) {
        let s = start.rounded(), end = (start + length).rounded()
        let first = ((end - s - gap) / 2).rounded(.down)
        let secondStart = s + first + gap
        return ((s, max(0, first)), (secondStart, max(0, end - secondStart)))
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }

    /// Two frames are the same placement if every edge is within `tolerance` points (apps
    /// round sizes to their own increments, e.g. terminals to character cells).
    public static func sameFrame(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 1) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}

extension CGRect {
    /// Whole points (origin rounded, size rounded), so targets are stable and comparable.
    var integralWithin: CGRect {
        CGRect(x: minX.rounded(), y: minY.rounded(), width: width.rounded(), height: height.rounded())
    }
}

/// A rect for logs, the status snapshot and debug replies: `{x, y, width, height}`.
public struct WinRect: Codable, Equatable, Sendable, CustomStringConvertible {
    public var x, y, width, height: Double

    public init(_ r: CGRect) {
        x = Double(r.minX); y = Double(r.minY); width = Double(r.width); height = Double(r.height)
    }

    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    /// Parses `"x,y,w,h"` (debug arguments).
    public static func parse(_ s: String) -> WinRect? {
        let parts = s.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 4, let x = parts[0], let y = parts[1], let w = parts[2], let h = parts[3],
              w > 0, h > 0 else { return nil }
        return WinRect(CGRect(x: x, y: y, width: w, height: h))
    }

    public var description: String {
        func f(_ d: Double) -> String { d.rounded() == d ? String(Int(d)) : String(d) }
        return "\(f(x)),\(f(y)) \(f(width))×\(f(height))"
    }
}
