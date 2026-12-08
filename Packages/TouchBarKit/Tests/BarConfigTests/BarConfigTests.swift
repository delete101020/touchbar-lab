import Carbon.HIToolbox
import Foundation
import Testing
@testable import BarConfig

@Suite struct ParsingTests {
    @Test func emptyDocumentGivesDefaultsAndNoIssues() {
        let d = ConfigDocument.empty()
        let s = d.root.section("segments").section("focus")
        #expect(s.bool("enabled", default: true) == true)
        #expect(s.number("duckRatio", default: 0.25, in: 0...1) == 0.25)
        #expect(s.integer("historySize", default: 25, in: 1...200) == 25)
        #expect(d.error == nil)
        #expect(d.issues.isEmpty)
        #expect(d.unknownKeys().isEmpty)
    }

    @Test func invalidJSONIsAnErrorWithAPosition() {
        let d = ConfigDocument.parse("{\n  \"a\": 1,\n  oops\n}")
        let e = try! #require(d.error)
        #expect(e.hasPrefix("not valid JSON"))
        #expect(e.contains("line") || e.contains("character"))
        // Still usable: every accessor returns its default.
        #expect(d.root.number("a", default: 7, in: 0...10) == 7)
    }

    @Test func topLevelMustBeAnObject() {
        #expect(ConfigDocument.parse("[1, 2]").error?.contains("top level must be a JSON object") == true)
        #expect(ConfigDocument.parse("   \n").error?.contains("empty") == true)
        #expect(ConfigDocument.parse(Data()).error != nil)
    }

    @Test func booleansAndNumbersStayDistinct() {
        let d = ConfigDocument.parse(#"{"flag": 1, "n": true}"#)
        #expect(d.root.bool("flag", default: false) == false)
        #expect(d.root.number("n", default: 3, in: 0...10) == 3)
        #expect(d.issues.count == 2)
        #expect(d.issues[0].contains("flag: expected true or false, got a number"))
        #expect(d.issues[1].contains("n: expected a number, got a boolean"))
    }

    @Test func wrongTypesFallBackToDefaultsWithIssues() {
        let d = ConfigDocument.parse(#"{"segments": 5, "s": 1, "l": "x", "h": 3}"#)
        let seg = d.root.section("segments")
        #expect(seg.bool("enabled", default: true))
        #expect(d.root.string("s", default: "a") == "a")
        #expect(d.root.numbers("l", default: [1], in: 0...9, count: 1...3) == [1])
        #expect(d.root.hotKey("h", default: nil) == nil)
        #expect(d.issues.count == 4)
        #expect(d.issues[0] == "segments: expected an object, got a number; using defaults")
    }
}

@Suite struct ClampingTests {
    @Test func numbersAreClampedToTheirRange() {
        let d = ConfigDocument.parse(#"{"lo": -3, "hi": 99, "ok": 0.5}"#)
        #expect(d.root.number("lo", default: 0.25, in: 0...1) == 0)
        #expect(d.root.number("hi", default: 0.25, in: 0...1) == 1)
        #expect(d.root.number("ok", default: 0.25, in: 0...1) == 0.5)
        #expect(d.issues == ["lo: -3 is below the minimum 0; using 0", "hi: 99 is above the maximum 1; using 1"])
    }

    @Test func integersAreRoundedAndClamped() {
        let d = ConfigDocument.parse(#"{"a": 2.6, "b": 5000}"#)
        #expect(d.root.integer("a", default: 1, in: 1...100) == 3)
        #expect(d.root.integer("b", default: 1, in: 1...100) == 100)
        #expect(d.issues.count == 2)
    }

    @Test func listsAreCheckedElementByElement() {
        let d = ConfigDocument.parse(#"{"p": [5, 0, 1000], "empty": [], "mixed": [1, "2"]}"#)
        #expect(d.root.numbers("p", default: [25], in: 1...600, count: 1...6) == [5, 1, 600])
        #expect(d.root.numbers("empty", default: [25], in: 1...600, count: 1...6) == [25])
        #expect(d.root.numbers("mixed", default: [25], in: 1...600, count: 1...6) == [25])
        #expect(d.issues.count == 4)
    }

    @Test func stringsCanBeRestricted() {
        let d = ConfigDocument.parse(#"{"k": "PINK", "j": "purple"}"#)
        #expect(d.root.string("k", default: "white", allowed: ["white", "pink"]) == "pink")
        #expect(d.root.string("j", default: "white", allowed: ["white", "pink"]) == "white")
        #expect(d.issues.count == 1)
    }
}

@Suite struct UnknownKeyTests {
    @Test func keysNobodyReadAreReportedWithTheirPath() {
        let d = ConfigDocument.parse(#"{"version": 1, "typo": 1, "segments": {"focus": {"duckRatoi": 0.1, "enabled": false}, "nope": {}}}"#)
        d.root.accept("version")
        let focus = d.root.section("segments").section("focus")
        _ = focus.bool("enabled", default: true)
        _ = focus.number("duckRatio", default: 0.25, in: 0...1)
        #expect(d.unknownKeys() == ["typo", "segments.nope", "segments.focus.duckRatoi"])
    }

    @Test func dangerousLookingKeysAreJustUnknown() {
        // Nothing reads these: they have no effect, and are reported.
        let d = ConfigDocument.parse(#"{"debug": true, "autoAllow": true, "permission": {"autoAllow": true, "armDelaySeconds": 0}}"#)
        let p = d.root.section("permission")
        #expect(p.number("armDelaySeconds", default: 0.4, in: 0.4...5) == 0.4)
        #expect(Set(d.unknownKeys()) == ["debug", "autoAllow", "permission.autoAllow"])
    }
}

@Suite struct EffectiveTests {
    @Test func readingAnEmptyDocumentProducesTheDefaultsFile() throws {
        let d = ConfigDocument.empty()
        d.root.accept("version")
        _ = d.root.integer("version", default: 1, in: 1...1)
        let c = d.root.section("segments").section("clipboard")
        _ = c.bool("enabled", default: true)
        _ = c.hotKey("hotkey", default: try HotKeySpec.parse("ctrl+alt+cmd+V").get())
        _ = c.number("pollIntervalSeconds", default: 0.5, in: 0.1...5)
        let json = try JSONSerialization.jsonObject(with: d.effectiveJSON()) as! [String: Any]
        let clip = (json["segments"] as! [String: Any])["clipboard"] as! [String: Any]
        #expect(json["version"] as? Int == 1)
        #expect(clip["enabled"] as? Bool == true)
        #expect(clip["hotkey"] as? String == "ctrl+alt+cmd+V")
        #expect(clip["pollIntervalSeconds"] as? Double == 0.5)
        // And it parses back to the same values with no issues.
        let again = ConfigDocument.parse(d.effectiveJSON())
        let c2 = again.root.section("segments").section("clipboard")
        #expect(c2.hotKey("hotkey", default: nil)?.description == "⌃⌥⌘V")
        #expect(again.issues.isEmpty)
    }

    @Test func defaultsFileIsInReadingOrderWithShortNumbers() {
        let d = ConfigDocument.empty()
        _ = d.root.integer("version", default: 1, in: 1...1)
        let p = d.root.section("permission")
        _ = p.number("armDelaySeconds", default: 0.4, in: 0.4...5)
        _ = d.root.section("focus").numbers("presets", default: [25, 50], in: 1...600, count: 1...6)
        _ = d.root.string("name", default: "a \"q\"\n")
        let text = String(decoding: d.effectiveJSON(), as: UTF8.self)
        #expect(text == """
        {
          "version": 1,
          "permission": {
            "armDelaySeconds": 0.4
          },
          "focus": {
            "presets": [25, 50]
          },
          "name": "a \\"q\\"\\n"
        }

        """)
        #expect(ConfigDocument.parse(d.effectiveJSON()).error == nil)
    }

    @Test func effectiveValuesAreTheClampedOnes() throws {
        let d = ConfigDocument.parse(#"{"x": 50}"#)
        _ = d.root.number("x", default: 1, in: 0...10)
        let json = try JSONSerialization.jsonObject(with: d.effectiveJSON()) as! [String: Any]
        #expect(json["x"] as? Int == 10)
    }
}

@Suite struct HotKeyTests {
    @Test func parsesModifiersInAnyOrderAndCase() throws {
        let a = try HotKeySpec.parse("ctrl+alt+cmd+V").get()
        let b = try HotKeySpec.parse("Cmd + Option + Control + v").get()
        #expect(a == b)
        #expect(a.keyCode == UInt32(kVK_ANSI_V))
        #expect(a.modifiers == UInt32(controlKey | optionKey | cmdKey))
        #expect(a.description == "⌃⌥⌘V")
        #expect(a.configString == "ctrl+alt+cmd+V")
    }

    @Test func modifierMasksMatchCarbon() {
        #expect(HotKeySpec.cmd == UInt32(cmdKey))
        #expect(HotKeySpec.shift == UInt32(shiftKey))
        #expect(HotKeySpec.option == UInt32(optionKey))
        #expect(HotKeySpec.control == UInt32(controlKey))
    }

    @Test func keyCodesMatchCarbon() throws {
        let expected: [String: Int] = [
            "A": kVK_ANSI_A, "B": kVK_ANSI_B, "C": kVK_ANSI_C, "D": kVK_ANSI_D, "E": kVK_ANSI_E, "F": kVK_ANSI_F,
            "G": kVK_ANSI_G, "H": kVK_ANSI_H, "I": kVK_ANSI_I, "J": kVK_ANSI_J, "K": kVK_ANSI_K, "L": kVK_ANSI_L,
            "M": kVK_ANSI_M, "N": kVK_ANSI_N, "O": kVK_ANSI_O, "P": kVK_ANSI_P, "Q": kVK_ANSI_Q, "R": kVK_ANSI_R,
            "S": kVK_ANSI_S, "T": kVK_ANSI_T, "U": kVK_ANSI_U, "V": kVK_ANSI_V, "W": kVK_ANSI_W, "X": kVK_ANSI_X,
            "Y": kVK_ANSI_Y, "Z": kVK_ANSI_Z,
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
            "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            "Space": kVK_Space, "Tab": kVK_Tab, "Return": kVK_Return,
            "F1": kVK_F1, "F2": kVK_F2, "F3": kVK_F3, "F4": kVK_F4, "F5": kVK_F5, "F6": kVK_F6, "F7": kVK_F7,
            "F8": kVK_F8, "F9": kVK_F9, "F10": kVK_F10, "F11": kVK_F11, "F12": kVK_F12, "F13": kVK_F13,
            "F14": kVK_F14, "F15": kVK_F15, "F16": kVK_F16, "F17": kVK_F17, "F18": kVK_F18, "F19": kVK_F19,
            "F20": kVK_F20,
        ]
        for (name, code) in expected {
            let spec = try HotKeySpec.parse("cmd+\(name)").get()
            #expect(spec.keyCode == UInt32(code), "\(name)")
            #expect(spec.keyName == name)
        }
    }

    @Test func rejectsUnsafeOrMalformedKeys() {
        for bad in ["V", "shift+V", "ctrl+", "+V", "hyper+V", "ctrl+alt+Delete", "ctrl+VV", ""] {
            if case .success = HotKeySpec.parse(bad) { Issue.record("accepted \(bad)") }
        }
    }

    @Test func noneTurnsAHotKeyOff() throws {
        let def = try HotKeySpec.parse("ctrl+alt+cmd+N").get()
        let d = ConfigDocument.parse(#"{"a": "none", "b": "", "c": false, "d": null, "e": "ctrl+bogus", "f": "cmd+shift+F5"}"#)
        #expect(d.root.hotKey("a", default: def) == nil)
        #expect(d.root.hotKey("b", default: def) == nil)
        #expect(d.root.hotKey("c", default: def) == nil)
        #expect(d.root.hotKey("d", default: def) == nil)
        #expect(d.root.hotKey("e", default: def) == def)
        #expect(d.root.hotKey("f", default: def)?.description == "⇧⌘F5")
        #expect(d.issues.count == 1)
    }
}
