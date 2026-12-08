import ClaudeStatusCore
import Foundation

/// Tiny logger: stderr + `~/Library/Application Support/ClaudeStatus/claude-status.log`.
final class AppLog: @unchecked Sendable {
    static let shared = AppLog()
    private let lock = NSLock()
    private var handle: FileHandle?
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    func open(path: String) {
        lock.lock(); defer { lock.unlock() }
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = FileHandle(forWritingAtPath: path)
        _ = try? handle?.seekToEnd()
    }

    func callAsFunction(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)\n"
        let data = Data(line.utf8)
        lock.lock(); defer { lock.unlock() }
        FileHandle.standardError.write(data)
        try? handle?.write(contentsOf: data)
    }
}

let log = AppLog.shared
