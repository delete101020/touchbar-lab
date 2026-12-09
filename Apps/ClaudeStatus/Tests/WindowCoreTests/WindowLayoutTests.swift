import BarConfig
import CoreGraphics
import Foundation
import Testing
@testable import WindowCore

// A 13" MacBook Pro at default scaling: 1440×900, menu bar 25 pt at the top (Cocoa:
// visible frame stops 25 pt below the top), Dock hidden.
private let laptop = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))
// An external 1920×1080 to the right, bottoms aligned, Dock on it (70 pt at the bottom).
private let external = ScreenInfo(frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                                  visibleFrame: CGRect(x: 1440, y: 70, width: 1920, height: 985))
// A window on the laptop, AX coordinates (top-left origin).
private let win = CGRect(x: 100, y: 100, width: 800, height: 600)

@Suite struct CoordinateTests {
    @Test func flipIsItsOwnInverse() {
        let r = CGRect(x: 10, y: 40, width: 300, height: 200)
        let once = Coordinates.flip(r, primaryHeight: 900)
        #expect(once == CGRect(x: 10, y: 660, width: 300, height: 200))
        #expect(Coordinates.flip(once, primaryHeight: 900) == r)
    }

    @Test func primaryIsTheScreenAtOrigin() {
        // NSScreen.screens lists the key screen first; the primary is the one at (0,0).
        #expect(Coordinates.primaryHeight([external, laptop]) == 900)
        #expect(Coordinates.primaryHeight([]) == nil)
    }

    @Test func visibleFrameTopIsBelowTheMenuBarInAX() {
        // The maximized window's AX top edge is the menu bar height.
        let t = WindowLayout.target(.maximize, window: win, screens: [laptop])
        #expect(t == CGRect(x: 0, y: 25, width: 1440, height: 875))
    }

    @Test func screenAbovePrimaryHasNegativeAXY() {
        let above = ScreenInfo(frame: CGRect(x: 0, y: 900, width: 1440, height: 900),
                               visibleFrame: CGRect(x: 0, y: 900, width: 1440, height: 900))
        let onAbove = CGRect(x: 100, y: -800, width: 400, height: 300)   // AX: above the primary
        let t = WindowLayout.target(.maximize, window: onAbove, screens: [laptop, above])
        #expect(t == CGRect(x: 0, y: -900, width: 1440, height: 900))
    }
}

@Suite struct TargetTests {
    @Test func halves() {
        #expect(WindowLayout.target(.leftHalf, window: win, screens: [laptop]) == CGRect(x: 0, y: 25, width: 720, height: 875))
        #expect(WindowLayout.target(.rightHalf, window: win, screens: [laptop]) == CGRect(x: 720, y: 25, width: 720, height: 875))
    }

    @Test func quarters() {
        // visible height 875 is odd: the bottom quarter gets 437, the top one 438.
        #expect(WindowLayout.target(.topLeft, window: win, screens: [laptop]) == CGRect(x: 0, y: 25, width: 720, height: 438))
        #expect(WindowLayout.target(.topRight, window: win, screens: [laptop]) == CGRect(x: 720, y: 25, width: 720, height: 438))
        #expect(WindowLayout.target(.bottomLeft, window: win, screens: [laptop]) == CGRect(x: 0, y: 463, width: 720, height: 437))
        #expect(WindowLayout.target(.bottomRight, window: win, screens: [laptop]) == CGRect(x: 720, y: 463, width: 720, height: 437))
    }

    @Test func quartersTileTheVisibleFrameExactly() {
        for gap in [0, 5, 10] as [CGFloat] {
            let qs: [WindowAction] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
            let rects = qs.compactMap { WindowLayout.target($0, window: win, screens: [laptop], gap: gap) }
            #expect(rects.count == 4)
            for i in 0..<4 { for j in (i + 1)..<4 { #expect(!rects[i].intersects(rects[j])) } }
            let area = rects.reduce(0) { $0 + $1.width * $1.height }
            // Visible 1440×875 minus outer gaps, minus one gap strip in each direction.
            let w = 1440 - 3 * gap, h = 875 - 3 * gap
            #expect(area == w * h)
        }
    }

    @Test func gapsInsetEdgesAndSeparateTiles() {
        let l = WindowLayout.target(.leftHalf, window: win, screens: [laptop], gap: 8)!
        let r = WindowLayout.target(.rightHalf, window: win, screens: [laptop], gap: 8)!
        #expect(l.minX == 8 && l.minY == 25 + 8 && l.height == 875 - 16)
        #expect(r.minX - l.maxX == 8)
        let rightEdge: CGFloat = 1440 - 8
        #expect(r.maxX == rightEdge)
        #expect(WindowLayout.target(.maximize, window: win, screens: [laptop], gap: 8) == CGRect(x: 8, y: 33, width: 1424, height: 859))
    }

    @Test func absurdGapNeverInvertsTheArea() {
        let tiny = ScreenInfo(frame: CGRect(x: 0, y: 0, width: 40, height: 30), visibleFrame: CGRect(x: 0, y: 0, width: 40, height: 30))
        let t = WindowLayout.target(.maximize, window: CGRect(x: 0, y: 0, width: 10, height: 10), screens: [tiny], gap: 32)!
        #expect(t.width >= 1 && t.height >= 1)
    }

    @Test func centreKeepsSize() {
        let t = WindowLayout.target(.center, window: win, screens: [laptop])!
        #expect(t.size == win.size)
        // Cocoa y = 437.5 - 300 = 137.5 -> 138, so AX y = 900 - 738 = 162.
        #expect(t == CGRect(x: 320, y: 162, width: 800, height: 600))
    }

    @Test func centreShrinksAWindowLargerThanTheScreen() {
        let huge = CGRect(x: 0, y: 0, width: 3000, height: 2000)
        let t = WindowLayout.target(.center, window: huge, screens: [laptop])!
        #expect(t == CGRect(x: 0, y: 25, width: 1440, height: 875))
    }

    @Test func usesTheScreenTheWindowIsMostlyOn() {
        // Straddling, mostly on the external: AX y counts from the laptop's top (900 tall).
        let straddle = CGRect(x: 1300, y: 100, width: 800, height: 400)
        let t = WindowLayout.target(.leftHalf, window: straddle, screens: [laptop, external])!
        // External visible frame in AX: top = 900 - (70 + 985) = -155.
        #expect(t == CGRect(x: 1440, y: -155, width: 960, height: 985))
    }

    @Test func offscreenWindowGoesToTheNearestScreen() {
        let lost = CGRect(x: -2000, y: 100, width: 400, height: 300)
        let t = WindowLayout.target(.maximize, window: lost, screens: [external, laptop])!
        #expect(t == CGRect(x: 0, y: 25, width: 1440, height: 875))
    }

    @Test func noScreensOrRestoreGiveNil() {
        #expect(WindowLayout.target(.maximize, window: win, screens: []) == nil)
        #expect(WindowLayout.target(.restore, window: win, screens: [laptop]) == nil)
        #expect(WindowLayout.target(.nextDisplay, window: win, screens: [laptop]) == nil)
    }
}

@Suite struct NextDisplayTests {
    @Test func leftHalfStaysALeftHalf() {
        let l = WindowLayout.target(.leftHalf, window: win, screens: [laptop, external])!
        let moved = WindowLayout.target(.nextDisplay, window: l, screens: [laptop, external])!
        #expect(moved == CGRect(x: 1440, y: -155, width: 960, height: 985))
    }

    @Test func cyclesInLeftToRightOrderWhateverTheListOrder() {
        let onExternal = CGRect(x: 1600, y: 0, width: 500, height: 400)
        // Wraps around from the rightmost back to the laptop, with the list in either order.
        for screens in [[laptop, external], [external, laptop]] {
            let t = WindowLayout.target(.nextDisplay, window: onExternal, screens: screens)!
            #expect(t.minX >= 0 && t.maxX <= 1440)
            #expect(t.minY >= 25 && t.maxY <= 900)
        }
    }

    @Test func staysInsideTheDestination() {
        let big = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let t = WindowLayout.target(.nextDisplay, window: big, screens: [laptop, external], gap: 4)!
        #expect(t == CGRect(x: 1444, y: -151, width: 1912, height: 977))
    }

    @Test func offeredOnlyWithTwoScreens() {
        #expect(!WindowAction.offered(screenCount: 1).contains(.nextDisplay))
        #expect(WindowAction.offered(screenCount: 2).contains(.nextDisplay))
        #expect(WindowAction.offered(screenCount: 1).last == .restore)
    }
}

@Suite struct FrameHistoryTests {
    let a = CGRect(x: 1, y: 2, width: 300, height: 200)
    let b = CGRect(x: 0, y: 25, width: 720, height: 875)

    @Test func restoreIsAOneStepUndo() {
        var h = FrameHistory<Int>()
        h.recordMove(1, from: a, to: b)
        #expect(h.previous(1) == a)
        #expect(h.popPrevious(1) == a)
        #expect(h.popPrevious(1) == nil)
    }

    @Test func aNoOpMoveKeepsTheRealBefore() {
        var h = FrameHistory<Int>()
        h.recordMove(1, from: a, to: b)
        h.recordMove(1, from: b, to: CGRect(x: 0.5, y: 25, width: 720, height: 875))   // same place again
        #expect(h.previous(1) == a)
    }

    @Test func perWindowAndBounded() {
        var h = FrameHistory<Int>(capacity: 2)
        h.recordMove(1, from: a, to: b)
        h.recordMove(2, from: b, to: a)
        h.recordMove(3, from: a, to: b)
        #expect(h.count == 2)
        #expect(h.previous(1) == nil)   // oldest dropped
        #expect(h.previous(2) == b && h.previous(3) == a)
        h.removeAll()
        #expect(h.count == 0)
    }
}

@Suite struct WindowSettingsTests {
    @Test func defaults() {
        let doc = ConfigDocument.empty()
        let s = WindowSettings.read(doc.root.section("segments").section("windows"))
        #expect(s.gapPoints == 0)
        #expect(s.hotKey == nil)   // no global hot key unless the user asks
        let json = String(decoding: doc.effectiveJSON(), as: UTF8.self)
        #expect(json.contains("\"gapPoints\": 0"))
        #expect(json.contains("\"hotkey\": \"none\""))
    }

    @Test func clampsAndParses() {
        let doc = ConfigDocument.parse(#"{"segments": {"windows": {"gapPoints": 99, "hotkey": "ctrl+alt+cmd+W"}}}"#)
        let s = WindowSettings.read(doc.root.section("segments").section("windows"))
        #expect(s.gapPoints == 32)
        #expect(s.hotKey?.configString.lowercased() == "ctrl+alt+cmd+w")
        #expect(doc.issues.count == 1)
    }

    @Test func badValuesFallBack() {
        let doc = ConfigDocument.parse(#"{"segments": {"windows": {"gapPoints": -3, "hotkey": 7}}}"#)
        let s = WindowSettings.read(doc.root.section("segments").section("windows"))
        #expect(s.gapPoints == 0)
        #expect(s.hotKey == nil)
        #expect(doc.issues.count == 2)
    }
}

@Suite struct WinRectTests {
    @Test func parse() {
        #expect(WinRect.parse("10, 20,300,200")?.cgRect == CGRect(x: 10, y: 20, width: 300, height: 200))
        #expect(WinRect.parse("1,2,3") == nil)
        #expect(WinRect.parse("1,2,0,4") == nil)
        #expect(WinRect.parse("a,b,c,d") == nil)
    }
}
