import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Minimal blocking/poll-based Unix domain socket helpers (no Foundation streams,
/// so the hook CLI stays fast and predictable).
public enum UnixSocket {
    public enum Failure: Error { case pathTooLong, socket(Int32), connect(Int32), bind(Int32), listen(Int32), timeout }

    public static func makeAddress(_ path: String) throws -> (sockaddr_un, socklen_t) {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < cap else { throw Failure.pathTooLong }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sa_family_t>.size + MemoryLayout<UInt8>.size + bytes.count + 1)
        addr.sun_len = UInt8(truncatingIfNeeded: len)
        return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }

    public static func ignoreSIGPIPE(fd: Int32) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Connects with a timeout. Fails fast (ENOENT / ECONNREFUSED) when no app listens.
    public static func connect(path: String, timeoutMs: Int32) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.socket(errno) }
        ignoreSIGPIPE(fd: fd)
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        do {
            var (addr, len) = try makeAddress(path)
            let r = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, len) }
            }
            if r != 0 {
                let e = errno
                guard e == EINPROGRESS || e == EAGAIN else { throw Failure.connect(e) }
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                guard poll(&pfd, 1, timeoutMs) == 1 else { throw Failure.timeout }
                var soErr: Int32 = 0
                var sl = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &sl)
                guard soErr == 0 else { throw Failure.connect(soErr) }
            }
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    /// Writes all bytes (blocking fd). Returns false on any error.
    @discardableResult
    public static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard var p = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                let n = write(fd, p, left)
                if n < 0 { if errno == EINTR { continue }; return false }
                if n == 0 { return false }
                left -= n
                p = p.advanced(by: n)
            }
            return true
        }
    }

    public static func setSendTimeout(fd: Int32, ms: Int) {
        var tv = timeval(tv_sec: ms / 1000, tv_usec: Int32((ms % 1000) * 1000))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Reads until the first "\n" or EOF/error/timeout. Returns the line (without
    /// newline) or nil on EOF/timeout/error before a full line arrived.
    public static func readLine(fd: Int32, timeoutMs: Int, maxBytes: Int = 1 << 20) -> Data? {
        var buf = Data()
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let remaining = Int32(max(0, deadline.timeIntervalSinceNow * 1000))
            if remaining <= 0 { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, remaining)
            if pr < 0 { if errno == EINTR { continue }; return nil }
            if pr == 0 { return nil }
            let n = read(fd, &chunk, chunk.count)
            if n < 0 { if errno == EINTR { continue }; return nil }
            if n == 0 { return nil }
            buf.append(contentsOf: chunk[0..<n])
            if let nl = buf.firstIndex(of: 0x0A) { return buf[buf.startIndex..<nl] }
            if buf.count > maxBytes { return nil }
        }
    }
}
