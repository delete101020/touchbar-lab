import Foundation

/// Shared by every section of one document: problems found while reading, in order.
final class ConfigReport {
    var issues: [String] = []
}

/// One JSON object of the config file (the root, `segments.focus`, …), read through typed
/// accessors that never fail: a missing key yields the default, a value of the wrong type
/// yields the default plus an issue, a value out of range is clamped plus an issue.
///
/// Every accessor also records the value it settled on, so reading a section of an empty
/// document produces the complete defaults file (`ConfigDocument.effectiveJSON`), and keys
/// that nobody read are reported as unknown (`ConfigDocument.unknownKeys`).
///
/// Main-actor only by convention (the app reads and applies config on the main thread).
public final class ConfigSection: @unchecked Sendable {
    /// Dotted path from the root ("" for the root, "segments.focus").
    public let path: String
    let raw: [String: ConfigValue]
    let report: ConfigReport
    private var readKeys: Set<String> = []
    private var effective: [String: ConfigValue] = [:]
    private var children: [String: ConfigSection] = [:]
    /// Keys in the order they were first read (for a stable defaults file).
    private var order: [String] = []

    init(path: String, raw: [String: ConfigValue], report: ConfigReport) {
        self.path = path
        self.raw = raw
        self.report = report
    }

    /// An empty section (tests, and segments configured without a file).
    public static func empty(path: String = "") -> ConfigSection {
        ConfigSection(path: path, raw: [:], report: ConfigReport())
    }

    /// Problems found so far in the whole document this section belongs to.
    public var issues: [String] { report.issues }

    public func keyPath(_ key: String) -> String { path.isEmpty ? key : "\(path).\(key)" }

    /// Whether the file sets `key` (whatever its value).
    public func has(_ key: String) -> Bool { raw[key] != nil }

    /// Records a problem with `key` (for checks across keys, e.g. one bound below another).
    public func issue(_ key: String, _ message: String) {
        report.issues.append("\(keyPath(key)): \(message)")
    }

    private func mark(_ key: String, _ value: ConfigValue) {
        if !readKeys.contains(key) { order.append(key) }
        readKeys.insert(key)
        effective[key] = value
    }

    // MARK: Accessors

    public func bool(_ key: String, default def: Bool) -> Bool {
        var v = def
        switch raw[key] {
        case nil: break
        case .bool(let b)?: v = b
        case let other?: issue(key, "expected true or false, got \(other.typeName); using \(def)")
        }
        mark(key, .bool(v))
        return v
    }

    /// A number clamped to `range`.
    public func number(_ key: String, default def: Double, in range: ClosedRange<Double>) -> Double {
        var v = def
        switch raw[key] {
        case nil: break
        case .number(let d)?: v = clamp(key, d, range)
        case let other?: issue(key, "expected a number, got \(other.typeName); using \(fmt(def))")
        }
        mark(key, .number(v))
        return v
    }

    /// A whole number clamped to `range` (a fractional value is rounded, with an issue).
    public func integer(_ key: String, default def: Int, in range: ClosedRange<Int>) -> Int {
        var v = def
        switch raw[key] {
        case nil: break
        case .number(let d)?:
            var r = d
            if d.rounded() != d {
                r = d.rounded()
                issue(key, "\(fmt(d)) is not a whole number; using \(fmt(r))")
            }
            v = Int(clamp(key, r, Double(range.lowerBound)...Double(range.upperBound)))
        case let other?: issue(key, "expected a whole number, got \(other.typeName); using \(def)")
        }
        mark(key, .number(Double(v)))
        return v
    }

    /// A list of numbers, each clamped to `range`, with `count` elements allowed.
    /// An empty or malformed list yields the default.
    public func numbers(_ key: String, default def: [Double], in range: ClosedRange<Double>,
                        count: ClosedRange<Int>) -> [Double] {
        var v = def
        switch raw[key] {
        case nil: break
        case .array(let a)?:
            let nums = a.compactMap { if case .number(let d) = $0 { return d } else { return nil } }
            if nums.count != a.count {
                issue(key, "every element must be a number; using \(fmtList(def))")
            } else if !count.contains(nums.count) {
                issue(key, "expected \(count.lowerBound)…\(count.upperBound) numbers, got \(nums.count); using \(fmtList(def))")
            } else {
                v = nums.map { clamp(key, $0, range) }
            }
        case let other?: issue(key, "expected a list of numbers, got \(other.typeName); using \(fmtList(def))")
        }
        mark(key, .array(v.map { .number($0) }))
        return v
    }

    /// A string from `allowed` (case-insensitive) or any string when `allowed` is nil.
    public func string(_ key: String, default def: String, allowed: [String]? = nil) -> String {
        var v = def
        switch raw[key] {
        case nil: break
        case .string(let s)?:
            if let allowed {
                if let match = allowed.first(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) {
                    v = match
                } else {
                    issue(key, "\"\(s)\" is not one of \(allowed.joined(separator: ", ")); using \"\(def)\"")
                }
            } else {
                v = s
            }
        case let other?: issue(key, "expected a string, got \(other.typeName); using \"\(def)\"")
        }
        mark(key, .string(v))
        return v
    }

    /// A global hot key such as `"ctrl+alt+cmd+V"`. `""`, `"none"`, `false` or `null`
    /// turn it off (nil). An unparseable value yields the default, with an issue.
    public func hotKey(_ key: String, default def: HotKeySpec?) -> HotKeySpec? {
        var v = def
        switch raw[key] {
        case nil: break
        case .null?, .bool(false)?: v = nil
        case .string(let s)?:
            let t = s.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.lowercased() == "none" || t.lowercased() == "off" {
                v = nil
            } else {
                switch HotKeySpec.parse(t) {
                case .success(let spec): v = spec
                case .failure(let e): issue(key, "\(e.message); using \(def?.configString ?? "none")")
                }
            }
        case let other?:
            issue(key, "expected a string like \"ctrl+alt+cmd+V\" (or \"none\"), got \(other.typeName); using \(def?.configString ?? "none")")
        }
        mark(key, .string(v?.configString ?? "none"))
        return v
    }

    /// A nested object. Missing → an empty section (all defaults); not an object → an
    /// empty section plus an issue.
    public func section(_ key: String) -> ConfigSection {
        if let c = children[key] { return c }
        var sub: [String: ConfigValue] = [:]
        switch raw[key] {
        case nil: break
        case .object(let o)?: sub = o
        case let other?: issue(key, "expected an object, got \(other.typeName); using defaults")
        }
        let c = ConfigSection(path: keyPath(key), raw: sub, report: report)
        children[key] = c
        if !readKeys.contains(key) { order.append(key) }
        readKeys.insert(key)
        return c
    }

    /// Marks a key as known without reading it (e.g. `"version"`, comments).
    public func accept(_ key: String) {
        if raw[key] != nil {
            if !readKeys.contains(key) { order.append(key) }
            readKeys.insert(key)
            effective[key] = raw[key]
        }
    }

    // MARK: Results

    /// Dotted paths of keys present in the file that no accessor read.
    public func unknownKeys() -> [String] {
        var out = raw.keys.filter { !readKeys.contains($0) }.sorted().map(keyPath)
        for k in order { if let c = children[k] { out += c.unknownKeys() } }
        return out
    }

    /// The values every accessor settled on (defaults where the file said nothing).
    public func effectiveValue() -> ConfigValue {
        var o: [String: ConfigValue] = effective
        for (k, c) in children { o[k] = c.effectiveValue() }
        return .object(o)
    }

    /// Pretty JSON of `effectiveValue()`, keys in the order they were first read (so the
    /// defaults file reads top-down like the code), numbers in their shortest form.
    public func renderJSON(indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent + 1)
        var lines: [String] = []
        for k in order {
            let v: String
            if let c = children[k] {
                v = c.renderJSON(indent: indent + 1)
            } else if let e = effective[k] {
                v = e.json
            } else {
                continue
            }
            lines.append("\(pad)\(ConfigValue.string(k).json): \(v)")
        }
        if lines.isEmpty { return "{}" }
        return "{\n" + lines.joined(separator: ",\n") + "\n" + String(repeating: "  ", count: indent) + "}"
    }

    // MARK: Helpers

    private func clamp(_ key: String, _ d: Double, _ range: ClosedRange<Double>) -> Double {
        if d < range.lowerBound {
            issue(key, "\(fmt(d)) is below the minimum \(fmt(range.lowerBound)); using \(fmt(range.lowerBound))")
            return range.lowerBound
        }
        if d > range.upperBound {
            issue(key, "\(fmt(d)) is above the maximum \(fmt(range.upperBound)); using \(fmt(range.upperBound))")
            return range.upperBound
        }
        return d
    }

    private func fmt(_ d: Double) -> String {
        d.rounded() == d && abs(d) < 1e15 ? String(Int(d)) : String(d)
    }

    private func fmtList(_ a: [Double]) -> String { "[" + a.map(fmt).joined(separator: ", ") + "]" }
}
