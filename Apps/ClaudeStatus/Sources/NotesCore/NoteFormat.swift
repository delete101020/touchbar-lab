import Foundation

/// A local calendar day as `YYYY-MM-DD` (the daily note's file name, the task list's date).
/// Built from calendar components, not a DateFormatter, so the result never depends on the
/// user's locale or calendar system settings beyond the injected `Calendar`.
public enum DayStamp {
    public static func string(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// `HH:mm`, 24-hour.
    public static func time(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// Whether `s` looks like `YYYY-MM-DD`.
    public static func isValid(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2 else { return false }
        return parts.allSatisfy { $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }
}

/// One note line as read back from a daily file.
public struct Note: Equatable, Sendable {
    /// `HH:mm`.
    public var time: String
    public var text: String

    public init(time: String, text: String) {
        self.time = time
        self.text = text
    }
}

/// Pure formatting of the daily Markdown file: `<dir>/YYYY-MM-DD.md` holding one
/// `- HH:mm text` line per note.
public enum NoteFormat {
    /// Longest note kept (characters); longer input is cut with "…".
    public static let maxLength = 2000

    public static func fileName(for date: Date, calendar: Calendar) -> String {
        DayStamp.string(for: date, calendar: calendar) + ".md"
    }

    /// The heading written when a day's file is created.
    public static func header(for date: Date, calendar: Calendar) -> String {
        "# \(DayStamp.string(for: date, calendar: calendar))\n\n"
    }

    /// Input reduced to one line: line breaks and tabs become spaces, runs of whitespace
    /// collapse, the ends are trimmed, and the result is cut at `maxLength`. nil if empty.
    public static func singleLine(_ text: String, maxLength: Int = NoteFormat.maxLength) -> String? {
        var out = ""
        out.reserveCapacity(min(text.count, maxLength + 1))
        var pendingSpace = false
        var count = 0
        for ch in text {
            if ch.isWhitespace || ch.isNewline {
                pendingSpace = !out.isEmpty
                continue
            }
            // Drop other control characters (escape sequences and the like).
            if ch.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .control }) { continue }
            if pendingSpace { out.append(" "); pendingSpace = false; count += 1 }
            out.append(ch)
            count += 1
            if count > maxLength { break }
        }
        if out.isEmpty { return nil }
        if count > maxLength { out = String(out.prefix(max(0, maxLength - 1))) + "…" }
        return out
    }

    /// The line appended for a note (with its trailing newline), or nil for empty input.
    public static func line(_ text: String, at date: Date, calendar: Calendar) -> String? {
        guard let t = singleLine(text) else { return nil }
        return "- \(DayStamp.time(for: date, calendar: calendar)) \(t)\n"
    }

    /// Parses `- HH:mm text` lines (other lines are ignored) and returns the last `limit`,
    /// newest first.
    public static func recent(in content: String, limit: Int) -> [Note] {
        guard limit > 0 else { return [] }
        var notes: [Note] = []
        for raw in content.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            if let n = parse(raw) { notes.append(n) }
        }
        return Array(notes.suffix(limit).reversed())
    }

    /// One line, or nil if it is not a note line.
    public static func parse<S: StringProtocol>(_ line: S) -> Note? {
        let chars = Array(line)
        // "- " + "HH:mm" + " " + at least one character.
        guard chars.count >= 9, chars[0] == "-", chars[1] == " ", chars[4] == ":", chars[7] == " " else { return nil }
        let digits = [chars[2], chars[3], chars[5], chars[6]]
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let text = String(chars[8...]).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return Note(time: String(chars[2...6]), text: text)
    }
}
