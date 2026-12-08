import BarConfig
import ClaudeStatusCore
import Foundation

/// Owns the user's config file: loads it, hands the document to the app (which applies
/// its own part and passes `segments` to the host), reports problems, writes the defaults
/// file on first run, and reloads on request or when the file changes.
///
/// An invalid file never stops the app: it logs one clear line, runs on defaults, and the
/// menu shows "Config: ERROR".
@MainActor
final class ConfigManager {
    let path: String
    private(set) var health: ConfigHealth = .missing
    /// Issues and unknown keys of the last load (also logged).
    private(set) var warnings: [String] = []
    /// Applies a document: read every section the app and its segments use.
    var apply: ((ConfigDocument) -> Void)?
    /// After each load (menus / status refresh).
    var onReload: (() -> Void)?

    private var stamp: Stamp?
    private var watchTimer: Timer?

    private struct Stamp: Equatable {
        let mtime: TimeInterval
        let size: Int64
        let inode: UInt64
    }

    init(path: String) { self.path = path }

    /// First load. Writes the defaults file if there is none (never overwrites).
    func start(watchInterval: TimeInterval = 2) {
        load(reason: "launch", createIfMissing: true)
        let t = Timer(timeInterval: watchInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkForChange() }
        }
        RunLoop.main.add(t, forMode: .common)
        watchTimer = t
    }

    func stop() {
        watchTimer?.invalidate()
        watchTimer = nil
    }

    /// Menu "Reload Config".
    func reload() { load(reason: "menu", createIfMissing: false) }

    private func currentStamp() -> Stamp? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return Stamp(mtime: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9,
                     size: Int64(st.st_size), inode: UInt64(st.st_ino))
    }

    private func checkForChange() {
        let now = currentStamp()
        if now != stamp { load(reason: "file changed", createIfMissing: false) }
    }

    private func load(reason: String, createIfMissing: Bool) {
        stamp = currentStamp()
        let doc: ConfigDocument
        var missing = false
        if stamp == nil {
            missing = true
            doc = .empty()
        } else if let data = FileManager.default.contents(atPath: path) {
            doc = .parse(data)
        } else {
            doc = ConfigDocument.parse(Data())   // unreadable: reported as an error below
        }

        apply?(doc)

        if let e = doc.error {
            health = .error(e)
            warnings = []
            log("config: ERROR in \(path): \(e). Running on DEFAULTS until it is fixed (then Reload Config).")
        } else {
            warnings = doc.issues + doc.unknownKeys().map { "unknown key \($0) (ignored)" }
            for w in warnings { log("config: \(w)") }
            health = missing ? .missing : .ok(warnings: warnings.count)
            if missing {
                log("config: no file at \(path); using defaults (\(reason))")
            } else {
                log("config: loaded \(path) (\(reason); \(warnings.isEmpty ? "no warnings" : "\(warnings.count) warning(s)"))")
            }
        }

        if missing && createIfMissing { writeDefaults(doc) }
        onReload?()
    }

    /// The defaults file: every key the app and its segments read, with its default value.
    /// Created 0600 and only if absent (O_EXCL), so a file the user made is never replaced.
    private func writeDefaults(_ doc: ConfigDocument) {
        let data = doc.effectiveJSON() + Data("\n".utf8)
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            log("config: could not create \(path) (errno \(errno)); continuing on defaults")
            return
        }
        let ok = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) == $0.count }
        close(fd)
        if ok {
            log("config: created \(path) with the defaults")
            stamp = currentStamp()
            health = .ok(warnings: 0)
        } else {
            log("config: writing \(path) FAILED; continuing on defaults")
        }
    }
}
