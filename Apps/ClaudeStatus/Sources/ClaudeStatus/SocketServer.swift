import ClaudeStatusCore
import Darwin
import Foundation

/// One accepted client connection. Writes are serialized; `close()` only shuts the
/// socket down — the reader thread owns the fd and closes it when it exits.
final class Connection: @unchecked Sendable, Hashable {
    let fd: Int32
    let serial: Int
    private let lock = NSLock()
    private var isShutDown = false

    init(fd: Int32, serial: Int) {
        self.fd = fd
        self.serial = serial
    }

    @discardableResult
    func send(_ message: WireMessage) -> Bool {
        guard let line = try? message.encodedLine() else { return false }
        lock.lock(); defer { lock.unlock() }
        guard !isShutDown else { return false }
        return UnixSocket.writeAll(fd: fd, data: line)
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        guard !isShutDown else { return }
        isShutDown = true
        shutdown(fd, SHUT_RDWR)
    }

    static func == (a: Connection, b: Connection) -> Bool { a === b }
    func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }
}

/// Unix domain socket server (thread per connection; volumes are tiny).
final class SocketServer: @unchecked Sendable {
    enum StartError: Error, CustomStringConvertible {
        case alreadyRunning(String)
        case system(String, Int32)
        var description: String {
            switch self {
            case .alreadyRunning(let p): return "another ClaudeStatus instance is already listening on \(p)"
            case .system(let what, let e): return "\(what) failed: \(String(cString: strerror(e)))"
            }
        }
    }

    let path: String
    private let onMessage: @Sendable (Connection, WireMessage) -> Void
    private let onClose: @Sendable (Connection) -> Void
    private var listenFd: Int32 = -1
    private var serial = 0

    init(path: String,
         onMessage: @escaping @Sendable (Connection, WireMessage) -> Void,
         onClose: @escaping @Sendable (Connection) -> Void) {
        self.path = path
        self.onMessage = onMessage
        self.onClose = onClose
    }

    func start() throws {
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        chmod(dir, 0o700)

        // Single instance: if something answers on the socket, don't steal it.
        if FileManager.default.fileExists(atPath: path) {
            if let fd = try? UnixSocket.connect(path: path, timeoutMs: 200) {
                Darwin.close(fd)
                throw StartError.alreadyRunning(path)
            }
            unlink(path)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError.system("socket", errno) }
        var (addr, len) = try UnixSocket.makeAddress(path)
        let oldMask = umask(0o077)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
        }
        umask(oldMask)
        guard r == 0 else { let e = errno; Darwin.close(fd); throw StartError.system("bind \(path)", e) }
        chmod(path, 0o600)
        guard listen(fd, 32) == 0 else { let e = errno; Darwin.close(fd); throw StartError.system("listen", e) }
        listenFd = fd

        Thread.detachNewThread { [self] in acceptLoop() }
    }

    func stop() {
        if listenFd >= 0 {
            Darwin.close(listenFd)
            listenFd = -1
        }
        unlink(path)
    }

    private func acceptLoop() {
        let myUid = getuid()
        while true {
            let lfd = listenFd
            guard lfd >= 0 else { return }
            let cfd = accept(lfd, nil, nil)
            if cfd < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                return
            }
            // Only accept peers running as the same user.
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(cfd, &uid, &gid) == 0, uid == myUid else {
                Darwin.close(cfd)
                continue
            }
            UnixSocket.ignoreSIGPIPE(fd: cfd)
            UnixSocket.setSendTimeout(fd: cfd, ms: 500)
            serial += 1
            let conn = Connection(fd: cfd, serial: serial)
            Thread.detachNewThread { [self] in readLoop(conn) }
        }
    }

    private func readLoop(_ conn: Connection) {
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 16384)
        outer: while true {
            let n = read(conn.fd, &chunk, chunk.count)
            if n < 0 { if errno == EINTR { continue }; break }
            if n == 0 { break }
            buf.append(contentsOf: chunk[0..<n])
            if buf.count > 16 << 20 { break }  // runaway client
            while let nl = buf.firstIndex(of: 0x0A) {
                let line = buf[buf.startIndex..<nl]
                buf.removeSubrange(buf.startIndex...nl)
                if line.isEmpty { continue }
                if let msg = try? WireMessage.decode(line: Data(line)) {
                    onMessage(conn, msg)
                } else {
                    log("socket: ignoring malformed line (\(line.count) bytes) on conn #\(conn.serial)")
                }
            }
        }
        conn.close()
        Darwin.close(conn.fd)
        onClose(conn)
    }
}
