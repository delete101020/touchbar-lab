import Foundation

public enum NotesError: Error, Equatable, CustomStringConvertible {
    /// Nothing left after reducing the input to one line.
    case empty
    /// The day's path exists but is not a regular file (a directory, a symlink…).
    case notARegularFile
    case io(String, errno: Int32)

    public var description: String {
        switch self {
        case .empty: return "empty note"
        case .notARegularFile: return "not a regular file"
        case .io(let what, let e): return "\(what) failed (errno \(e))"
        }
    }
}

/// The daily note files in one directory. Appending never rewrites existing content: the
/// line goes out in a single `write(2)` on an `O_APPEND` descriptor (a new file is created
/// `0600`, exclusively, with a heading), and symlinks are refused.
public struct NoteFile: Sendable {
    public let directory: String
    /// Only the last part of a large file is read back for the recent list.
    public static let tailBytes = 256 * 1024

    public init(directory: String) {
        self.directory = directory
    }

    public func path(for date: Date, calendar: Calendar) -> String {
        (directory as NSString).appendingPathComponent(NoteFormat.fileName(for: date, calendar: calendar))
    }

    public struct Appended: Equatable, Sendable {
        public var path: String
        /// Characters of the note text as written (no time, no newline).
        public var length: Int
        /// The file was created by this append.
        public var created: Bool
    }

    /// Appends `- HH:mm text` to the day's file, creating the directory (0700) and the
    /// file (0600) when needed.
    @discardableResult
    public func append(_ text: String, at date: Date, calendar: Calendar) throws -> Appended {
        guard let text = NoteFormat.singleLine(text),
              let line = NoteFormat.line(text, at: date, calendar: calendar) else { throw NotesError.empty }
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw NotesError.io("creating the notes directory", errno: Int32((error as NSError).code))
        }
        let path = self.path(for: date, calendar: calendar)

        // New file: exclusive create, heading + line.
        var fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd >= 0 {
            defer { close(fd) }
            try writeAll(fd, NoteFormat.header(for: date, calendar: calendar) + line)
            return Appended(path: path, length: text.count, created: true)
        }
        guard errno == EEXIST else { throw NotesError.io("creating the day's file", errno: errno) }

        // Existing file: append only.
        fd = open(path, O_RDWR | O_APPEND | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            throw errno == ELOOP ? NotesError.notARegularFile : NotesError.io("opening the day's file", errno: errno)
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw NotesError.io("stat", errno: errno) }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw NotesError.notARegularFile }
        var out = line
        if st.st_size > 0 {
            // Keep the previous last line intact if it has no trailing newline.
            var last: UInt8 = 0
            if pread(fd, &last, 1, st.st_size - 1) == 1, last != UInt8(ascii: "\n") { out = "\n" + out }
        }
        try writeAll(fd, out)
        return Appended(path: path, length: text.count, created: false)
    }

    private func writeAll(_ fd: Int32, _ s: String) throws {
        let data = Array(s.utf8)
        // One write(2) for the common case; loop only on a short write.
        var offset = 0
        while offset < data.count {
            let n = data[offset...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                throw NotesError.io("writing the note", errno: errno)
            }
            offset += n
        }
    }

    /// The day's notes, newest first, at most `limit`. Empty if the file does not exist.
    public func recent(on date: Date, calendar: Calendar, limit: Int) -> [Note] {
        guard let content = readTail(path(for: date, calendar: calendar)) else { return [] }
        return NoteFormat.recent(in: content, limit: limit)
    }

    /// Number of note lines in the day's file (read from the tail only for huge files).
    public func count(on date: Date, calendar: Calendar) -> Int {
        guard let content = readTail(path(for: date, calendar: calendar)) else { return 0 }
        return NoteFormat.recent(in: content, limit: Int.max).count
    }

    public func exists(on date: Date, calendar: Calendar) -> Bool {
        var st = stat()
        return lstat(path(for: date, calendar: calendar), &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    private func readTail(_ path: String) -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        let size = UInt64(st.st_size)
        let start = size > UInt64(Self.tailBytes) ? size - UInt64(Self.tailBytes) : 0
        do {
            try handle.seek(toOffset: start)
            let data = try handle.readToEnd() ?? Data()
            var s = String(decoding: data, as: UTF8.self)
            if start > 0, let nl = s.firstIndex(of: "\n") { s = String(s[s.index(after: nl)...]) }   // partial first line
            return s
        } catch {
            return nil
        }
    }
}
