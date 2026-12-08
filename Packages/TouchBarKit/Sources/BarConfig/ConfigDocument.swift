import Foundation

/// A parsed config file. Parsing never throws: an unreadable or invalid file yields an
/// empty document (every accessor then returns its default) plus `error`.
public final class ConfigDocument: @unchecked Sendable {
    /// Why the file could not be used (nil = parsed fine, or no file at all).
    public let error: String?
    public let root: ConfigSection

    init(raw: [String: ConfigValue], error: String?) {
        self.error = error
        self.root = ConfigSection(path: "", raw: raw, report: ConfigReport())
    }

    /// No file: all defaults.
    public static func empty() -> ConfigDocument { ConfigDocument(raw: [:], error: nil) }

    public static func parse(_ data: Data) -> ConfigDocument {
        if data.isEmpty || String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ConfigDocument(raw: [:], error: "the file is empty (expected a JSON object)")
        }
        do {
            let v = try JSONDecoder().decode(ConfigValue.self, from: data)
            guard case .object(let o) = v else {
                return ConfigDocument(raw: [:], error: "the top level must be a JSON object { … }, got \(v.typeName)")
            }
            return ConfigDocument(raw: o, error: nil)
        } catch {
            return ConfigDocument(raw: [:], error: "not valid JSON: \(Self.describe(error))")
        }
    }

    public static func parse(_ text: String) -> ConfigDocument { parse(Data(text.utf8)) }

    /// Problems found while reading (type mismatches, clamped values).
    public var issues: [String] { root.issues }

    /// Keys nobody read.
    public func unknownKeys() -> [String] { root.unknownKeys() }

    /// Pretty-printed JSON of every value the readers settled on, in reading order.
    public func effectiveJSON() -> Data { Data((root.renderJSON() + "\n").utf8) }

    /// The decoder's message, which for syntax errors names the line and column.
    static func describe(_ error: Error) -> String {
        var e = error as NSError
        while let under = e.userInfo[NSUnderlyingErrorKey] as? NSError { e = under }
        if let d = e.userInfo[NSDebugDescriptionErrorKey] as? String, !d.isEmpty { return d }
        if case DecodingError.dataCorrupted(let ctx) = error { return ctx.debugDescription }
        return e.localizedDescription
    }
}
