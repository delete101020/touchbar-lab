import Foundation

/// RGBA colour parsed from a colour code (components 0...1).
public struct ClipColor: Equatable, Sendable, Codable {
    public var r: Double, g: Double, b: Double, a: Double
    public init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }
}

public enum ClipKind: Equatable, Sendable {
    case url
    case filePath
    case color(ClipColor)
    case json
    case shell
    case text
    case image

    /// Short stable name (logs / debug status).
    public var name: String {
        switch self {
        case .url: return "url"
        case .filePath: return "file"
        case .color: return "color"
        case .json: return "json"
        case .shell: return "shell"
        case .text: return "text"
        case .image: return "image"
        }
    }
}

/// Classifies copied text. Order matters: colour, URL, path, JSON, shell, text.
public enum ClipClassifier {
    public static func classify(_ raw: String) -> ClipKind {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return .text }
        if let c = parseColor(s) { return .color(c) }
        let singleLine = !s.contains("\n")
        if singleLine && isURL(s) { return .url }
        if singleLine && isFilePath(s) { return .filePath }
        if isJSON(s) { return .json }
        if isShell(s) { return .shell }
        return .text
    }

    // MARK: colour

    /// `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `rgb(r, g, b)`, `rgba(r, g, b, a)`.
    public static func parseColor(_ s: String) -> ClipColor? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") {
            let hex = String(t.dropFirst())
            guard [3, 4, 6, 8].contains(hex.count), hex.allSatisfy(\.isHexDigit) else { return nil }
            var digits = Array(hex)
            if digits.count <= 4 { digits = digits.flatMap { [$0, $0] } }
            var comps: [Double] = []
            for i in stride(from: 0, to: digits.count, by: 2) {
                guard let v = UInt8(String(digits[i...i + 1]), radix: 16) else { return nil }
                comps.append(Double(v) / 255)
            }
            return ClipColor(r: comps[0], g: comps[1], b: comps[2], a: comps.count == 4 ? comps[3] : 1)
        }
        let lower = t.lowercased()
        for prefix in ["rgba(", "rgb("] where lower.hasPrefix(prefix) && lower.hasSuffix(")") {
            let inner = lower.dropFirst(prefix.count).dropLast()
            let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 3 || parts.count == 4 else { return nil }
            var rgb: [Double] = []
            for p in parts.prefix(3) {
                guard let v = Double(p), (0...255).contains(v) else { return nil }
                rgb.append(v / 255)
            }
            var a = 1.0
            if parts.count == 4 {
                guard let v = Double(parts[3]), (0...1).contains(v) else { return nil }
                a = v
            }
            return ClipColor(r: rgb[0], g: rgb[1], b: rgb[2], a: a)
        }
        return nil
    }

    // MARK: URL / path

    static let urlSchemes: Set<String> = ["http", "https", "ftp", "ssh", "sftp", "file", "mailto", "git", "ws", "wss"]

    public static func isURL(_ s: String) -> Bool {
        guard !s.contains(where: \.isWhitespace), let colon = s.firstIndex(of: ":") else { return false }
        let scheme = s[s.startIndex..<colon].lowercased()
        guard urlSchemes.contains(scheme), let u = URL(string: s) else { return false }
        if scheme == "mailto" { return s.contains("@") }
        if scheme == "file" { return !u.path.isEmpty }
        return u.host != nil
    }

    public static func isFilePath(_ s: String) -> Bool {
        guard s.count < 1024 else { return false }
        guard s.hasPrefix("/") || s.hasPrefix("~/") else { return false }
        if s.hasPrefix("//") { return false }   // comment / protocol-relative
        let comps = s.split(separator: "/", omittingEmptySubsequences: true)
        guard !comps.isEmpty else { return false }
        // A path rarely contains shell syntax.
        return !s.contains(" | ") && !s.contains("&&") && !s.contains(";")
    }

    // MARK: JSON

    public static func isJSON(_ s: String) -> Bool {
        guard let f = s.first, f == "{" || f == "[", s.count < 2_000_000 else { return false }
        return (try? JSONSerialization.jsonObject(with: Data(s.utf8))) != nil
    }

    // MARK: shell

    static let commands: Set<String> = [
        "sudo", "git", "npm", "npx", "yarn", "pnpm", "brew", "cd", "ls", "cat", "echo", "curl", "wget", "docker",
        "kubectl", "ssh", "scp", "make", "swift", "python", "python3", "pip", "pip3", "node", "go", "cargo", "rm",
        "mv", "cp", "mkdir", "chmod", "chown", "grep", "rg", "find", "sed", "awk", "tar", "export", "source", "open",
        "defaults", "launchctl", "xcrun", "gh", "terraform", "aws", "gcloud", "ps", "kill", "pkill", "tail", "head",
        "claude", "uv", "bun", "deno", "rsync", "ln", "touch", "env", "which", "man",
    ]

    public static func isShell(_ s: String) -> Bool {
        if s.hasPrefix("#!/") { return true }
        let lines = s.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count <= 5, var first = lines.first.map(String.init) else { return false }
        if first.hasPrefix("$ ") { return true }
        first = first.trimmingCharacters(in: .whitespaces)
        let word = first.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        if commands.contains(word) { return true }
        // `./script.sh args`, `VAR=1 cmd`
        if word.hasPrefix("./") { return true }
        if word.contains("="), let next = first.split(separator: " ").dropFirst().first, commands.contains(String(next)) { return true }
        return false
    }
}
