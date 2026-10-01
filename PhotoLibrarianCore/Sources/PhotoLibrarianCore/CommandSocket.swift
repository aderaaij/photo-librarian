import Darwin
import Foundation
import Synchronization

public enum CommandSocketError: Error, LocalizedError, Equatable {
    /// A Unix socket's path has to fit in 104 bytes.
    case pathTooLong(String)
    /// Another copy of the app is listening there already.
    case inUse(String)
    /// Something that isn't a socket is at the path: it's left alone.
    case notASocket(String)
    /// Nothing is listening: the app isn't running, or isn't listening at that path.
    case notListening(String)
    case system(String, Int32)
    /// The other end went away mid-message.
    case closed
    case tooLarge

    public var errorDescription: String? {
        switch self {
        case .pathTooLong(let path): "The socket path is too long: \(path)"
        case .inUse(let path): "Another copy of Photo Librarian is listening at \(path)."
        case .notASocket(let path): "\(path) is there and isn't a socket, so it's left alone."
        case .notListening(let path): "Photo Librarian isn't listening at \(path)."
        case .system(let call, let code): "\(call) failed: \(String(cString: strerror(code)))"
        case .closed: "The connection closed before the answer was complete."
        case .tooLarge: "The message is too large."
        }
    }
}

/// Listens on a Unix socket for `photolib`, one request per connection.
///
/// The socket is the user's alone: mode 0600, and a connection from any other user is
/// dropped. A stale socket left by a copy of the app that crashed is replaced; one that a
/// running copy still answers on is not, and nothing that isn't a socket is ever removed.
public final class CommandListener: Sendable {
    public let path: String
    private let source: any DispatchSourceRead

    /// Starts listening. `accept` is called on a background queue for each connection.
    public init(path: String, accept: @escaping @Sendable (CommandConnection) -> Void) throws {
        self.path = path
        let address = try SocketAddress(path)
        if let existing = Self.identity(of: path) {
            guard existing.isSocket else { throw CommandSocketError.notASocket(path) }
            if CommandClientConnection.isListening(at: path) { throw CommandSocketError.inUse(path) }
            unlink(path)
        }
        try? FileManager.default.createDirectory(
            at: URL(filePath: path).deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CommandSocketError.system("socket", errno) }
        let bound = address.withPointer { bind(fd, $0, $1) }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw CommandSocketError.system("bind", code)
        }
        // Connecting takes write permission, which the default umask never gives others;
        // this takes the group's away too. Peers are checked to be this user regardless.
        chmod(path, 0o600)
        // What this listener made, so stopping removes that and nothing else: a copy of the
        // app started since may have its own socket here.
        let made = Self.identity(of: path)
        guard listen(fd, 16) == 0 else {
            let code = errno
            close(fd)
            if let made, Self.identity(of: path) == made { unlink(path) }
            throw CommandSocketError.system("listen", code)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        let queue = DispatchQueue(label: "com.ardennl.PhotoLibrarian.photolib.accept")
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler {
            while true {
                let client = Darwin.accept(fd, nil, nil)
                guard client >= 0 else { return }
                // Accepted sockets inherit non-blocking; a connection reads and writes blocking,
                // each on a queue of its own.
                _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
                var uid: uid_t = 0
                var gid: gid_t = 0
                guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else {
                    close(client)
                    continue
                }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                // A client that stops reading (suspended with ^Z, say) doesn't hold a queue forever.
                var timeout = timeval(tv_sec: 60, tv_usec: 0)
                setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                accept(CommandConnection(fd: client))
            }
        }
        source.setCancelHandler {
            close(fd)
            if let made, Self.identity(of: path) == made { unlink(path) }
        }
        source.resume()
    }

    /// What's at `path`, without following a link.
    struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
        let isSocket: Bool
    }

    static func identity(of path: String) -> Identity? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Identity(device: info.st_dev, inode: info.st_ino, isSocket: (info.st_mode & S_IFMT) == S_IFSOCK)
    }

    /// Stops listening and removes the socket.
    public func stop() {
        source.cancel()
    }
}

/// One `photolib` request, on the server's side.
public final class CommandConnection: Sendable {
    private let fd: Int32
    /// Writes go out in order, off the caller's thread; closing waits for them.
    private let writes = DispatchQueue(label: "com.ardennl.PhotoLibrarian.photolib.connection")
    private let isClosed = Mutex(false)

    init(fd: Int32) {
        self.fd = fd
    }

    /// The request: everything up to the first newline. A client that sends nothing for
    /// 30 seconds is dropped.
    public func readRequest(limit: Int = 4 << 20) async throws -> Data {
        let fd = fd
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var timeout = timeval(tv_sec: 30, tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                var reader = LineReader(fd: fd)
                do {
                    guard let line = try reader.next(limit: limit) else { throw CommandSocketError.closed }
                    continuation.resume(returning: line)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Sends one message, followed by a newline. Does nothing once the client has gone.
    public func send(_ message: Data) {
        let fd = fd
        writes.async { [self] in
            guard !isClosed.withLock({ $0 }) else { return }
            var line = message
            line.append(0x0A)
            if !writeAll(fd, line) { isClosed.withLock { $0 = true } }
        }
    }

    /// Closes once everything sent so far is written.
    public func close() {
        let fd = fd
        writes.async { [self] in
            isClosed.withLock { $0 = true }
            Darwin.close(fd)
        }
    }
}

/// `photolib`'s side of a request.
public final class CommandClientConnection {
    private let fd: Int32
    private var reader: LineReader

    public init(path: String) throws {
        let address = try SocketAddress(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CommandSocketError.system("socket", errno) }
        let connected = address.withPointer { connect(fd, $0, $1) }
        guard connected == 0 else {
            let code = errno
            close(fd)
            if code == ENOENT || code == ECONNREFUSED { throw CommandSocketError.notListening(path) }
            throw CommandSocketError.system("connect", code)
        }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        self.fd = fd
        reader = LineReader(fd: fd)
    }

    deinit {
        close(fd)
    }

    public func send(_ message: Data) throws {
        var line = message
        line.append(0x0A)
        guard writeAll(fd, line) else { throw CommandSocketError.closed }
    }

    /// The next line, or nil once the server has closed the connection.
    public func readLine(limit: Int = 512 << 20) throws -> Data? {
        try reader.next(limit: limit)
    }

    /// Whether something answers at `path`.
    public static func isListening(at path: String) -> Bool {
        (try? CommandClientConnection(path: path)) != nil
    }
}

/// Reads newline-separated messages off a socket.
struct LineReader {
    let fd: Int32
    private var buffer = Data()
    /// How much of the buffer is known to hold no newline: a long line is scanned once.
    private var scanned = 0

    init(fd: Int32) {
        self.fd = fd
    }

    /// The next line without its newline; nil at the end, and the rest when the last line
    /// has none.
    mutating func next(limit: Int) throws -> Data? {
        var chunk = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            if let newline = buffer[(buffer.startIndex + scanned)...].firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer = Data(buffer[buffer.index(after: newline)...])
                scanned = 0
                return Data(line)
            }
            scanned = buffer.count
            guard buffer.count <= limit else { throw CommandSocketError.tooLarge }
            let count = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw CommandSocketError.system("read", errno)
            }
            if count == 0 {
                guard !buffer.isEmpty else { return nil }
                defer {
                    buffer = Data()
                    scanned = 0
                }
                return buffer
            }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }
}

/// Writes every byte, or returns false once the other end has gone.
private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            let written = write(fd, bytes.baseAddress! + offset, bytes.count - offset)
            if written < 0 {
                if errno == EINTR { continue }
                return false
            }
            offset += written
        }
        return true
    }
}

private struct SocketAddress {
    private var address = sockaddr_un()

    init(_ path: String) throws {
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw CommandSocketError.pathTooLong(path) }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    }

    func withPointer<Result>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> Result) -> Result {
        var address = address
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}
