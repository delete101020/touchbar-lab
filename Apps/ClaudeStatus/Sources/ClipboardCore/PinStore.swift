import Foundation

/// Persists pinned snippets (text only) as JSON, mode 0600, written atomically.
/// Nothing else from the clipboard is ever written to disk.
public struct PinStore: Sendable {
    public let path: String

    public init(path: String) {
        self.path = path
    }

    struct File: Codable {
        var version: Int
        var pins: [Pin]
        struct Pin: Codable { var text: String }
    }

    public func load() -> [String] {
        guard let data = FileManager.default.contents(atPath: path),
              let file = try? JSONDecoder().decode(File.self, from: data),
              file.version == 1 else { return [] }
        return file.pins.map(\.text)
    }

    public func save(_ texts: [String]) throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(File(version: 1, pins: texts.map { .init(text: $0) }))
        // Create the temp file 0600 *before* writing content, then rename over.
        let tmp = path + ".tmp-\(getpid())"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_EXCL, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let ok = data.withUnsafeBytes { raw -> Bool in
            var p = raw.baseAddress!, left = raw.count
            while left > 0 {
                let n = write(fd, p, left)
                if n <= 0 { return false }
                left -= n; p = p.advanced(by: n)
            }
            return true
        }
        fchmod(fd, 0o600)
        close(fd)
        guard ok, rename(tmp, path) == 0 else {
            unlink(tmp)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
