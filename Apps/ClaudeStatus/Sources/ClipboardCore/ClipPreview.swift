import Foundation

/// Single-line, whitespace-collapsed preview text (~20 chars) for a clip.
public enum ClipPreview {
    public static let defaultLength = 20

    public static func collapse(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public static func truncate(_ s: String, to n: Int) -> String {
        guard s.count > n, n > 1 else { return s }
        return String(s.prefix(n - 1)) + "…"
    }

    /// Keeps the end (useful for paths): "…/Sources/main.swift".
    public static func truncateHead(_ s: String, to n: Int) -> String {
        guard s.count > n, n > 1 else { return s }
        return "…" + String(s.suffix(n - 1))
    }

    public static func text(for text: String, kind: ClipKind, maxLength n: Int = defaultLength) -> String {
        let c = collapse(text)
        switch kind {
        case .url:
            var t = c
            for p in ["https://", "http://"] where t.lowercased().hasPrefix(p) { t = String(t.dropFirst(p.count)) }
            if t.lowercased().hasPrefix("www.") { t = String(t.dropFirst(4)) }
            if t.hasSuffix("/") { t.removeLast() }
            return truncate(t, to: n)
        case .filePath:
            return truncateHead(c, to: n)
        case .color:
            return truncate(c.uppercased().hasPrefix("#") ? c.uppercased() : c, to: n)
        case .shell:
            let t = c.hasPrefix("$ ") ? String(c.dropFirst(2)) : c
            return truncate(t, to: n)
        case .json, .text, .image:
            return truncate(c, to: n)
        }
    }

    public static func imageLabel(pixelWidth: Int, pixelHeight: Int) -> String {
        "\(pixelWidth)×\(pixelHeight)"
    }
}
