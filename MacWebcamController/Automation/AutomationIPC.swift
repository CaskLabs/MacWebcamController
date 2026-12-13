import Darwin
import Foundation

/// Local-only Unix domain socket IPC (`AF_UNIX`) between the running MacWebcamController app
/// and the `mwc` CLI tool. Never binds any network interface or TCP/UDP port.
enum AutomationIPC {
    static let maxMessageBytes = 256 * 1024
    static let defaultTimeoutSeconds: TimeInterval = 15.0

    /// Returns a user-private Unix domain socket path that fits within Darwin's 104-byte `sun_path` limit.
    static func defaultSocketPath() -> String {
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let candidate = appSupport
                .appendingPathComponent("MacWebcamController", isDirectory: true)
                .appendingPathComponent("ipc.sock")
                .path
            if candidate.utf8.count < 100 {
                return candidate
            }
        }
        return "/tmp/mwc-\(getuid())/ipc.sock"
    }

    static func ensurePrivateDirectory(forSocketPath path: String) throws {
        let dirURL = URL(fileURLWithPath: path).deletingLastPathComponent()
        let fm = FileManager.default
        if !fm.fileExists(atPath: dirURL.path) {
            try fm.createDirectory(
                at: dirURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else {
            _ = chmod(dirURL.path, 0o700)
        }
    }

    fileprivate static func makeSockAddr(path: String) throws -> (sockaddr_un, socklen_t) {
        let bytes = Array(path.utf8)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < maxLen else {
            throw AutomationIPCError.pathTooLong(path)
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for i in 0..<bytes.count {
                raw[i] = bytes[i]
            }
            raw[bytes.count] = 0
        }
        return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }

    fileprivate static func configureSocket(_ fd: Int32, timeoutSeconds: TimeInterval) {
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        let wholeSeconds = Int(timeoutSeconds)
        let microSeconds = Int32((timeoutSeconds - Double(wholeSeconds)) * 1_000_000)
        var tv = timeval(tv_sec: wholeSeconds, tv_usec: microSeconds)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    fileprivate static func readLine(from fd: Int32, maxBytes: Int) throws -> Data {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.count < maxBytes {
            let remaining = maxBytes - buffer.count
            let count = Darwin.read(fd, &chunk, min(chunk.count, remaining))
            if count > 0 {
                if let newlineIndex = chunk[0..<count].firstIndex(of: 0x0A) {
                    buffer.append(contentsOf: chunk[0..<newlineIndex])
                    return buffer
                }
                buffer.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                break
            } else {
                if errno == EINTR { continue }
                throw AutomationIPCError.ioFailed(errno)
            }
        }
        guard !buffer.isEmpty else {
            throw AutomationIPCError.emptyMessage
        }
        return buffer
    }

    fileprivate static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalSent = 0
            while totalSent < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: totalSent), rawBuffer.count - totalSent)
                if written > 0 {
                    totalSent += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    throw AutomationIPCError.ioFailed(errno)
                }
            }
        }
    }
}

enum AutomationIPCError: Error, LocalizedError, Equatable {
    case pathTooLong(String)
    case socketUnavailable(String)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case connectFailed(Int32)
    case ioFailed(Int32)
    case emptyMessage
    case invalidPayload

    var errorDescription: String? {
        switch self {
        case .pathTooLong(let path):
            "IPC socket path exceeds macOS limit: \(path)"
        case .socketUnavailable(let path):
            "MacWebcamController IPC socket is not running at \(path)."
        case .bindFailed(let code):
            "Failed to bind local IPC socket (errno \(code))."
        case .listenFailed(let code):
            "Failed to listen on local IPC socket (errno \(code))."
        case .connectFailed(let code):
            "Could not connect to running MacWebcamController app (errno \(code))."
        case .ioFailed(let code):
            "Local IPC communication error (errno \(code))."
        case .emptyMessage:
            "Received an empty IPC message."
        case .invalidPayload:
            "Could not decode IPC JSON payload."
        }
    }
}

// MARK: - Local IPC Server (Hosted in MacWebcamController.app)

final class AutomationIPCServer: @unchecked Sendable {
    typealias RequestHandler = @Sendable (AutomationRequest) async -> AutomationResponse

    let socketPath: String
    private let handler: RequestHandler
    private let queue = DispatchQueue(label: "com.macwebcamcontroller.ipc.server", qos: .userInitiated)
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    init(socketPath: String = AutomationIPC.defaultSocketPath(), handler: @escaping RequestHandler) {
        self.socketPath = socketPath
        self.handler = handler
    }

    deinit {
        stop()
    }

    var isRunning: Bool {
        lock.withLock { listenFD >= 0 }
    }

    func start() throws {
        try lock.withLock {
            guard listenFD < 0 else { return }

            try AutomationIPC.ensurePrivateDirectory(forSocketPath: socketPath)
            // Remove any stale socket left from a previous crash.
            _ = unlink(socketPath)

            let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else {
                throw AutomationIPCError.bindFailed(errno)
            }

            var one: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            let flags = fcntl(fd, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }

            do {
                var (addr, len) = try AutomationIPC.makeSockAddr(path: socketPath)
                let bindResult = withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        Darwin.bind(fd, sockPtr, len)
                    }
                }
                guard bindResult == 0 else {
                    let err = errno
                    Darwin.close(fd)
                    throw AutomationIPCError.bindFailed(err)
                }

                // Restrict socket access strictly to the current user.
                _ = chmod(socketPath, 0o600)

                guard Darwin.listen(fd, 16) == 0 else {
                    let err = errno
                    Darwin.close(fd)
                    _ = unlink(socketPath)
                    throw AutomationIPCError.listenFailed(err)
                }
            } catch {
                throw error
            }

            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in
                self?.acceptPendingConnections()
            }
            source.setCancelHandler {
                Darwin.close(fd)
            }

            self.listenFD = fd
            self.acceptSource = source
            source.resume()
        }
    }

    func stop() {
        let sourceToCancel: DispatchSourceRead? = lock.withLock {
            let source = acceptSource
            acceptSource = nil
            listenFD = -1
            return source
        }
        sourceToCancel?.cancel()
        _ = unlink(socketPath)
    }

    private func acceptPendingConnections() {
        let serverFD = lock.withLock { listenFD }
        guard serverFD >= 0 else { return }

        while true {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(serverFD, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EWOULDBLOCK || errno == EAGAIN || errno == EBADF {
                    break
                }
                continue
            }

            // Ensure blocking mode with timeouts on the accepted client socket.
            let flags = fcntl(clientFD, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)
            }
            AutomationIPC.configureSocket(clientFD, timeoutSeconds: AutomationIPC.defaultTimeoutSeconds)

            let handler = self.handler
            Task.detached(priority: .userInitiated) {
                await Self.handleClient(fd: clientFD, handler: handler)
            }
        }
    }

    private static func handleClient(fd: Int32, handler: RequestHandler) async {
        defer { Darwin.close(fd) }

        let response: AutomationResponse
        do {
            let rawLine = try AutomationIPC.readLine(from: fd, maxBytes: AutomationIPC.maxMessageBytes)
            let request = try JSONDecoder().decode(AutomationRequest.self, from: rawLine)
            guard request.version == AutomationRequest.currentProtocolVersion else {
                response = .failure(
                    "Unsupported IPC protocol version \(request.version).",
                    code: "unsupported_protocol"
                )
                send(response, to: fd)
                return
            }
            response = await handler(request)
        } catch let error as DecodingError {
            response = .failure("Malformed IPC request JSON: \(error.localizedDescription)", code: "invalid_request")
        } catch {
            response = .failure("IPC request error: \(error.localizedDescription)", code: "ipc_error")
        }

        send(response, to: fd)
    }

    private static func send(_ response: AutomationResponse, to fd: Int32) {
        guard var data = try? JSONEncoder().encode(response) else { return }
        data.append(0x0A)
        try? AutomationIPC.writeAll(data, to: fd)
    }
}

// MARK: - Local IPC Client (Used by `mwc` CLI and tests)

struct AutomationIPCClient: Sendable {
    let socketPath: String
    let timeoutSeconds: TimeInterval

    init(
        socketPath: String = AutomationIPC.defaultSocketPath(),
        timeoutSeconds: TimeInterval = AutomationIPC.defaultTimeoutSeconds
    ) {
        self.socketPath = socketPath
        self.timeoutSeconds = timeoutSeconds
    }

    func send(_ command: AutomationCommand) throws -> AutomationResponse {
        try send(AutomationRequest(command: command))
    }

    func send(_ request: AutomationRequest) throws -> AutomationResponse {
        guard FileManager.default.fileExists(atPath: socketPath) else {
            throw AutomationIPCError.socketUnavailable(socketPath)
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw AutomationIPCError.connectFailed(errno)
        }
        defer { Darwin.close(fd) }

        AutomationIPC.configureSocket(fd, timeoutSeconds: timeoutSeconds)

        var (addr, len) = try AutomationIPC.makeSockAddr(path: socketPath)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, len)
            }
        }
        guard connectResult == 0 else {
            throw AutomationIPCError.connectFailed(errno)
        }

        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)
        try AutomationIPC.writeAll(payload, to: fd)

        let rawResponse = try AutomationIPC.readLine(from: fd, maxBytes: AutomationIPC.maxMessageBytes)
        guard let decoded = try? JSONDecoder().decode(AutomationResponse.self, from: rawResponse) else {
            throw AutomationIPCError.invalidPayload
        }
        return decoded
    }
}
