import Foundation

/// A "paste as …" variant of a text entry. To add one: write a type conforming to
/// this protocol, append it to `ClipTransforms.registry`, and add tests.
///
/// `apply` doubles as the detector: it returns nil whenever the transform does not
/// apply. Detection must be conservative — a wrong offer is worse than a missing one.
/// PRIVACY: inputs and results can be secrets (JWTs); never log them.
public protocol ClipTransform: Sendable {
    /// Stable identifier (debug commands, logs).
    var id: String { get }
    /// Short button label.
    var title: String { get }
    /// True for encoders that apply to (nearly) any text; false for transforms
    /// offered because the entry was recognised (JWT, timestamp, …).
    var isGeneric: Bool { get }
    func apply(_ text: String, kind: ClipKind) -> String?
}

extension ClipTransform {
    public var isGeneric: Bool { false }
}

/// An applicable transform with its precomputed result.
public struct TransformOffer: Equatable, Sendable {
    public var id: String
    public var title: String
    public var isGeneric: Bool
    public var result: String
}

public enum ClipTransforms {
    /// Entries larger than this are not offered any transform.
    public static let maxInputBytes = 64 * 1024
    /// Results larger than this are dropped (keeps memory and the bar bounded).
    public static let maxResultBytes = 256 * 1024

    /// Display order: recognised transforms first, generic encoders last.
    public static let registry: [any ClipTransform] = [
        JWTDecode(),
        TimestampToDate(utc: false),
        TimestampToDate(utc: true),
        DateToTimestamp(),
        JSONFormat(minify: false),
        JSONFormat(minify: true),
        ColorConvert(),
        Base64Decode(),
        URLDecode(),
        Base64Encode(),
        URLEncode(),
    ]

    public static func offers(for content: ClipContent,
                              registry: [any ClipTransform] = registry) -> [TransformOffer] {
        guard case .text(let text, let kind) = content, text.utf8.count <= maxInputBytes else { return [] }
        return registry.compactMap { t in
            guard let r = t.apply(text, kind: kind), r != text, !r.isEmpty, r.utf8.count <= maxResultBytes else { return nil }
            return TransformOffer(id: t.id, title: t.title, isGeneric: t.isGeneric, result: r)
        }
    }
}

// MARK: - Shared helpers

enum B64 {
    /// Decodes base64 or base64url (padding optional). Nil if not exactly one alphabet / malformed.
    static func decode(_ s: String) -> Data? {
        guard !s.isEmpty else { return nil }
        var body = Substring(s)
        while body.hasSuffix("=") { body = body.dropLast() }
        guard s.count - body.count <= 2, !body.contains("=") else { return nil }
        let std = body.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/") }
        let url = body.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        guard std || url else { return nil }
        if body.count % 4 == 1 { return nil }
        if s.count != body.count && s.count % 4 != 0 { return nil }   // padded but wrong length
        var t = String(body).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        t += String(repeating: "=", count: (4 - t.count % 4) % 4)
        return Data(base64Encoded: t)
    }

    /// Text that looks like something a person would read: valid UTF-8, no control
    /// characters except tab/newline, no replacement characters, mostly ASCII.
    static func readableText(_ data: Data) -> String? {
        guard let s = String(data: data, encoding: .utf8), !s.isEmpty else { return nil }
        var ascii = 0, total = 0
        for u in s.unicodeScalars {
            total += 1
            if u == "\u{FFFD}" { return nil }
            if u.properties.generalCategory == .control && !["\t", "\n", "\r"].contains(u) { return nil }
            if u.isASCII { ascii += 1 }
        }
        return Double(ascii) / Double(total) >= 0.75 ? s : nil
    }
}

enum JSONText {
    /// True for a syntactically valid JSON object or array.
    static func isContainer(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let f = t.first, f == "{" || f == "[" else { return false }
        return (try? JSONSerialization.jsonObject(with: Data(t.utf8))) != nil
    }

    /// Re-indents (or minifies) already-valid JSON token by token, so key order and
    /// number literals are preserved exactly.
    static func reformat(_ s: String, indent: Int?) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count + s.utf8.count / 4)
        let chars = Array(s.trimmingCharacters(in: .whitespacesAndNewlines))
        var depth = 0, i = 0
        func newline() {
            guard let indent else { return }
            out.append("\n")
            out.append(String(repeating: " ", count: depth * indent))
        }
        func nextSignificant(_ from: Int) -> Character? {
            var j = from
            while j < chars.count, chars[j].isWhitespace { j += 1 }
            return j < chars.count ? chars[j] : nil
        }
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "\"":
                out.append(c); i += 1
                while i < chars.count {
                    let d = chars[i]
                    out.append(d); i += 1
                    if d == "\\", i < chars.count { out.append(chars[i]); i += 1; continue }
                    if d == "\"" { break }
                }
                continue
            case "{", "[":
                out.append(c)
                let close: Character = c == "{" ? "}" : "]"
                if nextSignificant(i + 1) == close {
                    var j = i + 1
                    while chars[j] != close { j += 1 }
                    out.append(close); i = j + 1
                    continue
                }
                depth += 1; newline()
            case "}", "]":
                depth -= 1; newline(); out.append(c)
            case ",":
                out.append(c); newline()
            case ":":
                out.append(c)
                if indent != nil { out.append(" ") }
            default:
                if !c.isWhitespace { out.append(c) }
            }
            i += 1
        }
        return out
    }
}

// MARK: - Transforms

/// Decodes a JWT's header and payload. Does NOT verify the signature.
public struct JWTDecode: ClipTransform {
    public let id = "jwt-decode"
    public let title = "Decode JWT"
    public init() {}

    public func apply(_ text: String, kind: ClipKind) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = t.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        let urlAlphabet = { (p: Substring) in p.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }
        guard parts.allSatisfy(urlAlphabet) else { return nil }
        guard let h = B64.decode(String(parts[0])), let p = B64.decode(String(parts[1])),
              let hs = String(data: h, encoding: .utf8), let ps = String(data: p, encoding: .utf8),
              let header = try? JSONSerialization.jsonObject(with: h) as? [String: Any],
              (try? JSONSerialization.jsonObject(with: p) as? [String: Any]) != nil,
              header["alg"] is String
        else { return nil }
        return JSONText.reformat("{\"header\":\(hs),\"payload\":\(ps)}", indent: 2)
    }
}

/// 10-digit epoch seconds or 13-digit epoch milliseconds in 2001-01-01 ..< 2100-01-01.
public struct TimestampToDate: ClipTransform {
    public let utc: Bool
    public let timeZone: TimeZone
    public var id: String { utc ? "timestamp-utc" : "timestamp-local" }
    public var title: String { utc ? "Date (UTC)" : "Date (local)" }
    static let range: ClosedRange<Double> = 978_307_200...4_102_444_799   // 2001-01-01 ... 2099-12-31 UTC

    public init(utc: Bool, timeZone: TimeZone = .current) {
        self.utc = utc
        self.timeZone = utc ? TimeZone(identifier: "UTC")! : timeZone
    }

    public func apply(_ text: String, kind: ClipKind) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count == 10 || t.count == 13, t.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Double(t) else { return nil }
        let millis = t.count == 13
        let seconds = millis ? n / 1000 : n
        guard Self.range.contains(seconds) else { return nil }
        let f = ISO8601DateFormatter()
        f.timeZone = timeZone
        f.formatOptions = millis ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return f.string(from: Date(timeIntervalSince1970: seconds))
    }
}

/// An ISO 8601 / RFC 3339 date-time WITH an explicit offset (otherwise the instant is ambiguous).
public struct DateToTimestamp: ClipTransform {
    public let id = "date-timestamp"
    public let title = "Epoch seconds"
    public init() {}

    static let pattern = try! NSRegularExpression(
        pattern: #"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(\.\d{1,9})?(Z|[+-]\d{2}:\d{2})$"#)

    public func apply(_ text: String, kind: ClipKind) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = t as NSString
        guard t.count <= 40, let m = Self.pattern.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let base = ns.substring(with: m.range(at: 1))
        let fraction = m.range(at: 2).location == NSNotFound ? "" : ns.substring(with: m.range(at: 2))
        let zone = ns.substring(with: m.range(at: 3))
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        guard let date = f.date(from: base + zone) else { return nil }
        // Reject rolled-over dates (2026-02-30 etc.): formatting back in the same offset must round-trip.
        let offset: Int
        if zone == "Z" { offset = 0 } else {
            let sign = zone.hasPrefix("-") ? -1 : 1
            let hm = zone.dropFirst().split(separator: ":").compactMap { Int($0) }
            guard hm.count == 2, hm[0] <= 23, hm[1] <= 59 else { return nil }
            offset = sign * (hm[0] * 3600 + hm[1] * 60)
        }
        guard let tz = TimeZone(secondsFromGMT: offset) else { return nil }
        f.timeZone = tz
        guard f.string(from: date).hasPrefix(base) else { return nil }
        let secs = Int64(date.timeIntervalSince1970)
        let digits = fraction.dropFirst().reversed().drop(while: { $0 == "0" }).reversed()
        return digits.isEmpty ? String(secs) : "\(secs).\(String(digits))"
    }
}

public struct JSONFormat: ClipTransform {
    public let minify: Bool
    public var id: String { minify ? "json-minify" : "json-pretty" }
    public var title: String { minify ? "Minify JSON" : "Format JSON" }
    public init(minify: Bool) { self.minify = minify }

    public func apply(_ text: String, kind: ClipKind) -> String? {
        guard JSONText.isContainer(text) else { return nil }
        return JSONText.reformat(text, indent: minify ? nil : 2)
    }
}

/// Hex ↔ rgb()/rgba() for the colour kind.
public struct ColorConvert: ClipTransform {
    public let id = "color-convert"
    public let title = "Convert colour"
    public init() {}

    public func apply(_ text: String, kind: ClipKind) -> String? {
        guard case .color(let c) = kind else { return nil }
        let b = { (v: Double) in Int((v * 255).rounded()) }
        if text.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
            if c.a < 1 {
                let a = (c.a * 1000).rounded() / 1000
                return "rgba(\(b(c.r)), \(b(c.g)), \(b(c.b)), \(a == a.rounded() ? String(Int(a)) : String(a)))"
            }
            return "rgb(\(b(c.r)), \(b(c.g)), \(b(c.b)))"
        }
        let hex = String(format: "#%02X%02X%02X", b(c.r), b(c.g), b(c.b))
        return c.a < 1 ? hex + String(format: "%02X", b(c.a)) : hex
    }
}

/// Base64 / base64url that decodes to readable UTF-8 text.
public struct Base64Decode: ClipTransform {
    public let id = "base64-decode"
    public let title = "Base64 decode"
    public init() {}

    public func apply(_ text: String, kind: ClipKind) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "").replacingOccurrences(of: "\n", with: "")
        guard t.count >= 8 else { return nil }
        // Ordinary words are base64-legal; require something words rarely have.
        let hasMarker = t.contains { $0.isNumber || "+/=-_".contains($0) }
        guard hasMarker || t.count >= 24 else { return nil }
        guard let data = B64.decode(t), data.count >= 4, let s = B64.readableText(data) else { return nil }
        return s
    }
}

public struct Base64Encode: ClipTransform {
    public let id = "base64-encode"
    public let title = "Base64 encode"
    public var isGeneric: Bool { true }
    public init() {}

    public func apply(_ text: String, kind: ClipKind) -> String? {
        Data(text.utf8).base64EncodedString()
    }
}

/// Only when the text contains percent-escapes and all of them decode cleanly.
public struct URLDecode: ClipTransform {
    public let id = "url-decode"
    public let title = "URL decode"
    public init() {}

    static let escape = try! NSRegularExpression(pattern: "%[0-9A-Fa-f]{2}")

    public func apply(_ text: String, kind: ClipKind) -> String? {
        let ns = text as NSString
        guard Self.escape.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil,
              let d = text.removingPercentEncoding, d != text else { return nil }
        return d
    }
}

/// Component encoding (RFC 3986 unreserved characters kept), offered when it changes something.
public struct URLEncode: ClipTransform {
    public let id = "url-encode"
    public let title = "URL encode"
    public var isGeneric: Bool { true }
    public init() {}

    static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    public func apply(_ text: String, kind: ClipKind) -> String? {
        text.addingPercentEncoding(withAllowedCharacters: Self.unreserved)
    }
}
