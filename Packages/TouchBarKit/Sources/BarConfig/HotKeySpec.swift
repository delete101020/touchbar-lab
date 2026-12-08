import Foundation

/// A global hot key as written in the config file: modifiers and one key joined by `+`,
/// e.g. `"ctrl+alt+cmd+V"`, `"cmd+shift+F5"`. Values are Carbon's (`RegisterEventHotKey`),
/// hard-coded so this module stays Foundation-only; the tests check them against Carbon.
public struct HotKeySpec: Equatable, Sendable {
    public let keyCode: UInt32
    /// Carbon modifier mask (cmdKey | optionKey | …).
    public let modifiers: UInt32
    /// The key's name as used in the config ("V", "F5", "Space").
    public let keyName: String

    public static let cmd: UInt32 = 1 << 8       // cmdKey
    public static let shift: UInt32 = 1 << 9     // shiftKey
    public static let option: UInt32 = 1 << 11  // optionKey
    public static let control: UInt32 = 1 << 12 // controlKey

    public init(keyCode: UInt32, modifiers: UInt32, keyName: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyName = keyName
    }

    /// Menu-style form, modifiers in Apple's order: "⌃⌥⌘V".
    public var description: String {
        var s = ""
        if modifiers & Self.control != 0 { s += "⌃" }
        if modifiers & Self.option != 0 { s += "⌥" }
        if modifiers & Self.shift != 0 { s += "⇧" }
        if modifiers & Self.cmd != 0 { s += "⌘" }
        return s + keyName
    }

    /// Config-file form, the inverse of `parse`: "ctrl+alt+cmd+V".
    public var configString: String {
        var parts: [String] = []
        if modifiers & Self.control != 0 { parts.append("ctrl") }
        if modifiers & Self.option != 0 { parts.append("alt") }
        if modifiers & Self.shift != 0 { parts.append("shift") }
        if modifiers & Self.cmd != 0 { parts.append("cmd") }
        return (parts + [keyName]).joined(separator: "+")
    }

    public struct ParseError: Error, Equatable {
        public let message: String
    }

    static let modifierNames: [String: UInt32] = [
        "ctrl": control, "control": control, "⌃": control,
        "alt": option, "opt": option, "option": option, "⌥": option,
        "shift": shift, "⇧": shift,
        "cmd": cmd, "command": cmd, "⌘": cmd,
    ]

    /// ANSI key codes (kVK_*). Letters and digits by character, the rest by name.
    static let keyCodes: [String: UInt32] = {
        var m: [String: UInt32] = [
            "A": 0x00, "S": 0x01, "D": 0x02, "F": 0x03, "H": 0x04, "G": 0x05, "Z": 0x06, "X": 0x07,
            "C": 0x08, "V": 0x09, "B": 0x0B, "Q": 0x0C, "W": 0x0D, "E": 0x0E, "R": 0x0F, "Y": 0x10,
            "T": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "9": 0x19,
            "7": 0x1A, "8": 0x1C, "0": 0x1D, "O": 0x1F, "U": 0x20, "I": 0x22, "P": 0x23, "L": 0x25,
            "J": 0x26, "K": 0x28, "N": 0x2D, "M": 0x2E,
            "Return": 0x24, "Tab": 0x30, "Space": 0x31,
            "F1": 0x7A, "F2": 0x78, "F3": 0x63, "F4": 0x76, "F5": 0x60, "F6": 0x61, "F7": 0x62,
            "F8": 0x64, "F9": 0x65, "F10": 0x6D, "F11": 0x67, "F12": 0x6F, "F13": 0x69, "F14": 0x6B,
            "F15": 0x71, "F16": 0x6A, "F17": 0x40, "F18": 0x4F, "F19": 0x50, "F20": 0x5A,
        ]
        m["Enter"] = m["Return"]
        return m
    }()

    /// Parses `"ctrl+alt+cmd+V"`. Case-insensitive; at least one of ctrl / alt / cmd is
    /// required, so a plain key (or shift+key) can never be grabbed system-wide.
    public static func parse(_ text: String) -> Result<HotKeySpec, ParseError> {
        let parts = text.split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, let last = parts.last, !last.isEmpty else {
            return .failure(ParseError(message: "\"\(text)\" is not a hot key (expected modifiers and a key, e.g. \"ctrl+alt+cmd+V\")"))
        }
        var mods: UInt32 = 0
        for p in parts.dropLast() {
            guard let m = modifierNames[p.lowercased()] else {
                return .failure(ParseError(message: "unknown modifier \"\(p)\" in \"\(text)\" (use ctrl, alt, shift, cmd)"))
            }
            mods |= m
        }
        guard mods & (control | option | cmd) != 0 else {
            return .failure(ParseError(message: "\"\(text)\" needs at least one of ctrl, alt, cmd"))
        }
        guard let (name, code) = lookupKey(last) else {
            return .failure(ParseError(message: "unknown key \"\(last)\" in \"\(text)\" (use A–Z, 0–9, F1–F20, Space, Tab, Return)"))
        }
        return .success(HotKeySpec(keyCode: code, modifiers: mods, keyName: name))
    }

    private static func lookupKey(_ k: String) -> (String, UInt32)? {
        if k.count == 1 {
            let u = k.uppercased()
            return keyCodes[u].map { (u, $0) }
        }
        let lower = k.lowercased()
        guard let name = keyCodes.keys.first(where: { $0.lowercased() == lower }) else { return nil }
        return (name == "Enter" ? "Return" : name, keyCodes[name]!)
    }
}
