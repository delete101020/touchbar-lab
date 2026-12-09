import Foundation

/// Persists the task list as JSON (`{"version":1,"day":"YYYY-MM-DD","tasks":[…]}`), mode
/// 0600, written to a temp file and renamed over.
public struct TodayStore: Sendable {
    public static let version = 1
    public let path: String

    public init(path: String) {
        self.path = path
    }

    struct File: Codable {
        var version: Int
        var day: String
        var tasks: [TodayTask]
    }

    public static func encode(_ list: TodayList) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(File(version: version, day: list.day, tasks: list.tasks))
    }

    /// nil for anything unreadable: wrong version, bad date, malformed JSON.
    public static func decode(_ data: Data) -> TodayList? {
        guard let f = try? JSONDecoder().decode(File.self, from: data),
              f.version == version, DayStamp.isValid(f.day) else { return nil }
        return TodayList(day: f.day, tasks: f.tasks)
    }

    public enum LoadResult: Equatable, Sendable {
        case missing
        case loaded(TodayList)
        /// The file exists but could not be read; it is left untouched until the next save.
        case unreadable
    }

    public func load() -> LoadResult {
        guard FileManager.default.fileExists(atPath: path) else { return .missing }
        guard let data = FileManager.default.contents(atPath: path), let list = Self.decode(data) else { return .unreadable }
        return .loaded(list)
    }

    public func save(_ list: TodayList) throws {
        try SecureFile.writeAtomically(try Self.encode(list), to: path)
    }
}

/// The task list plus its settings, clock and store: every read rolls the day over first,
/// every change is saved. Not thread-safe (the app uses it on the main thread).
public struct TodayBook: Sendable {
    public private(set) var list: TodayList
    public var settings: TodaySettings
    public let clock: DayClock
    public let store: TodayStore?
    /// The last save error, if any (for the log; cleared by a successful save).
    public private(set) var saveError: String?
    /// The stored file existed but could not be read at load (it is replaced on the next save).
    public let loadedUnreadable: Bool

    /// Loads the stored list as stored (call `rollOver()` once the settings are applied;
    /// every change rolls over first anyway). An unreadable file starts an empty list.
    public init(store: TodayStore?, settings: TodaySettings = TodaySettings(), clock: DayClock = DayClock()) {
        self.store = store
        self.settings = settings
        self.clock = clock
        var loaded = TodayList(day: clock.today)
        var unreadable = false
        switch store?.load() {
        case .loaded(let l)?: loaded = l
        case .unreadable?: unreadable = true
        case .missing?, nil: break
        }
        list = loaded
        loadedUnreadable = unreadable
    }

    /// Brings the list to today's date. Returns true if the day changed (and saves).
    @discardableResult
    public mutating func rollOver() -> Bool {
        let today = clock.today
        guard list.day != today else { return false }
        list = list.rolledOver(to: today, carryOver: settings.carryOver)
        save()
        return true
    }

    public var isFull: Bool { list.isFull(max: settings.maxTasks) }

    @discardableResult
    public mutating func add(_ text: String) -> TodayList.AddResult {
        rollOver()
        let r = list.add(text, max: settings.maxTasks)
        if case .added = r { save() }
        return r
    }

    @discardableResult
    public mutating func toggle(_ id: UUID) -> Bool? {
        rollOver()
        let r = list.toggle(id)
        if r != nil { save() }
        return r
    }

    @discardableResult
    public mutating func delete(_ id: UUID) -> TodayTask? {
        rollOver()
        let r = list.delete(id)
        if r != nil { save() }
        return r
    }

    public mutating func removeAll() {
        list.tasks = []
        save()
    }

    private mutating func save() {
        guard let store else { return }
        do {
            try store.save(list)
            saveError = nil
        } catch {
            saveError = "\(error)"
        }
    }
}

/// Owner-only atomic writes (shared by the task list; same scheme as the clipboard pins).
public enum SecureFile {
    /// Creates the parent directory (0700) if needed, writes `data` to a 0600 temp file
    /// created exclusively, then renames it over `path`.
    public static func writeAtomically(_ data: Data, to path: String) throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let tmp = path + ".tmp-\(getpid())-\(UInt32.random(in: 0...UInt32.max))"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let ok = data.withUnsafeBytes { raw -> Bool in
            guard var p = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                let n = write(fd, p, left)
                if n < 0, errno == EINTR { continue }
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
