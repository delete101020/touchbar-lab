import Foundation

/// Rough context-size estimate from a session transcript (JSONL): the `usage` of the
/// last main-chain assistant message, input + cache-read + cache-creation tokens.
/// Always reads the path given by the hook event (works for any profile/config dir).
public enum TranscriptTokens {
    /// Reads only the last `tailBytes` of the file.
    public static func contextTokens(transcriptPath: String, tailBytes: Int = 512 * 1024) -> Int? {
        guard let fh = FileHandle(forReadingAtPath: transcriptPath) else { return nil }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd() else { return nil }
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        try? fh.seek(toOffset: start)
        guard let data = try? fh.readToEnd() else { return nil }
        return contextTokens(jsonlTail: data)
    }

    public static func contextTokens(jsonlTail data: Data) -> Int? {
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        for line in lines.reversed() {
            // Cheap pre-filter before JSON parsing.
            guard line.count < 4_000_000,
                  let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  obj["type"] as? String == "assistant",
                  (obj["isSidechain"] as? Bool) != true,
                  let msg = obj["message"] as? [String: Any],
                  let usage = msg["usage"] as? [String: Any] else { continue }
            func n(_ k: String) -> Int { (usage[k] as? NSNumber)?.intValue ?? 0 }
            let total = n("input_tokens") + n("cache_read_input_tokens") + n("cache_creation_input_tokens")
            if total > 0 { return total }
        }
        return nil
    }

    /// 176_412 -> "176k", 1_234_567 -> "1.2M", 950 -> "950".
    public static func format(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return "\(n / 1_000)k" }
        return "\(n)"
    }
}
