import Foundation

/// Today's glass count, persisted as `{"version":1,"day":"yyyy-MM-dd","glasses":n}`,
/// mode 0600, written atomically (temp file + rename). Nothing else is stored.
public struct WaterLogStore: Sendable {
    public let path: String

    public init(path: String) { self.path = path }

    public struct Entry: Codable, Equatable, Sendable {
        public var version = 1
        public var day: String
        public var glasses: Int

        public init(day: String, glasses: Int) {
            self.day = day
            self.glasses = glasses
        }
    }

    /// nil when there is no file or it cannot be read (the count then starts at 0).
    public func load() -> Entry? {
        guard let data = FileManager.default.contents(atPath: path),
              let e = try? JSONDecoder().decode(Entry.self, from: data), e.version == 1 else { return nil }
        return Entry(day: e.day, glasses: min(max(0, e.glasses), BreakTuning.maxGlasses))
    }

    public func save(_ e: Entry) throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(e)
        let tmp = path + ".tmp-\(getpid())"
        unlink(tmp)
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL, 0o600)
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
