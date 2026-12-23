import Foundation
#if canImport(Network)
import Network

/// Real loopback HTTP transport only; all replies are authored and no model is executed.
final class LoopbackHTTPFixture: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "journey.fixture.http")
    private let lock = NSLock()
    private var ready: CheckedContinuation<URL, any Error>?
    private var received: [Data] = []
    private var receivedPaths: [String] = []
    private var connections: [NWConnection] = []
    private var holdResponses: Bool
    private var pendingResponses: [@Sendable () -> Void] = []
    let reply: Data
    let routes: [String: Data]
    var bodies: [Data] { lock.withLock { received } }
    var paths: [String] { lock.withLock { receivedPaths } }
    init(reply: Data, routes: [String: Data] = [:], holdResponses: Bool = false) throws {
        self.reply = reply
        self.routes = routes
        self.holdResponses = holdResponses
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }
    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { ready = continuation }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    guard let port = self.listener.port, let url = URL(string: "http://127.0.0.1:\(port.rawValue)") else { return }
                    self.finishReady(.success(url))
                case .failed(let error): self.finishReady(.failure(error))
                case .cancelled: self.finishReady(.failure(CancellationError()))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                self.lock.withLock { self.connections.append(connection) }
                let request = FixtureRequest(connection: connection, owner: self)
                connection.start(queue: self.queue); request.receive()
            }
            listener.start(queue: queue)
        }
    }
    func stop() {
        listener.cancel()
        lock.withLock { pendingResponses = []; return connections }.forEach { $0.cancel() }
        finishReady(.failure(CancellationError()))
        listener.newConnectionHandler = nil; listener.stateUpdateHandler = nil
    }
    private func finishReady(_ result: Result<URL, any Error>) {
        let waiter = lock.withLock { let value = ready; ready = nil; return value }; waiter?.resume(with: result)
    }
    fileprivate func record(_ body: Data, path: String) { lock.withLock { received.append(body); receivedPaths.append(path) } }
    func releaseResponses() {
        let pending = lock.withLock {
            holdResponses = false
            let pending = pendingResponses; pendingResponses = []; return pending
        }
        pending.forEach { $0() }
    }
    fileprivate func respond(to connection: NWConnection, path: String) {
        let bytes = routes[path] ?? reply
        let send: @Sendable () -> Void = {
            connection.send(content: bytes, contentContext: .finalMessage, isComplete: true,
                completion: .contentProcessed { [connection] _ in connection.cancel() })
        }
        let sendNow = lock.withLock {
            if holdResponses { pendingResponses.append(send); return false }
            return true
        }
        if sendNow { send() }
    }
    static func response(_ body: Data = Data("{}".utf8), status: String = "200 OK", extra: String = "", includeLength: Bool = true) -> Data {
        Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nConnection: close\r\n\(includeLength ? "Content-Length: \(body.count)\r\n" : "")\(extra)\r\n".utf8) + body
    }
}
private final class FixtureRequest: @unchecked Sendable {
    let connection: NWConnection
    let owner: LoopbackHTTPFixture
    var buffer = Data()
    init(connection: NWConnection, owner: LoopbackHTTPFixture) { self.connection = connection; self.owner = owner }
    func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, complete, error in
            if let data { buffer.append(data) }
            guard error == nil, buffer.count <= 4 * 1024 * 1024 else { connection.cancel(); return }
            if let boundary = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let header = String(decoding: buffer[..<boundary.lowerBound], as: UTF8.self)
                let length = header.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.split(separator: ":", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                if buffer.count - boundary.upperBound >= length {
                    let path = header.components(separatedBy: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                    owner.record(Data(buffer[boundary.upperBound..<(boundary.upperBound + length)]), path: path)
                    owner.respond(to: connection, path: path); return
                }
            }
            if complete { connection.cancel() } else { receive() }
        }
    }
}
#elseif canImport(Glibc)
import Glibc

/// Real loopback HTTP transport only; all replies are authored and no model is executed.
/// Off Apple platforms (no Network framework) the same fixture over POSIX sockets.
final class LoopbackHTTPFixture: @unchecked Sendable {
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var received: [Data] = []
    private var receivedPaths: [String] = []
    private var open: Set<Int32> = []
    private var holdResponses: Bool
    private var pendingResponses: [@Sendable () -> Void] = []
    let reply: Data
    let routes: [String: Data]
    var bodies: [Data] { lock.withLock { received } }
    var paths: [String] { lock.withLock { receivedPaths } }
    init(reply: Data, routes: [String: Data] = [:], holdResponses: Bool = false) throws {
        self.reply = reply
        self.routes = routes
        self.holdResponses = holdResponses
    }
    func start() async throws -> URL {
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        guard bound == 0, named == 0, listen(fd, 16) == 0 else { close(fd); throw POSIXError(.EADDRNOTAVAIL) }
        lock.withLock { listener = fd }
        let port = UInt16(bigEndian: address.sin_port)
        Thread { [self] in
            while true {
                let connection = accept(fd, nil, nil)
                guard connection >= 0 else { return }
                lock.withLock { _ = open.insert(connection) }
                Thread { [self] in serve(connection) }.start()
            }
        }.start()
        guard let url = URL(string: "http://127.0.0.1:\(port)") else { throw POSIXError(.EINVAL) }
        return url
    }
    func stop() {
        let (fd, connections) = lock.withLock {
            pendingResponses = []
            let value = (listener, open); listener = -1; open = []; return value
        }
        if fd >= 0 { shutdown(fd, Int32(SHUT_RDWR)); close(fd) }
        connections.forEach { shutdown($0, Int32(SHUT_RDWR)); close($0) }
    }
    func releaseResponses() {
        let pending = lock.withLock {
            holdResponses = false
            let pending = pendingResponses; pendingResponses = []; return pending
        }
        pending.forEach { $0() }
    }
    private func finish(_ connection: Int32) {
        let wasOpen = lock.withLock { open.remove(connection) != nil }
        if wasOpen { close(connection) }
    }
    private func serve(_ connection: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while buffer.count <= 4 * 1024 * 1024 {
            let count = recv(connection, &chunk, chunk.count, 0)
            guard count > 0 else { break }
            buffer.append(contentsOf: chunk[0..<count])
            guard let boundary = buffer.range(of: Data("\r\n\r\n".utf8)) else { continue }
            let header = String(decoding: buffer[..<boundary.lowerBound], as: UTF8.self)
            let length = header.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.split(separator: ":", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)) } ?? 0
            guard buffer.count - boundary.upperBound >= length else { continue }
            let path = header.components(separatedBy: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            lock.withLock { received.append(Data(buffer[boundary.upperBound..<(boundary.upperBound + length)])); receivedPaths.append(path) }
            let bytes = routes[path] ?? reply
            let send: @Sendable () -> Void = { [self] in
                _ = bytes.withUnsafeBytes { Glibc.send(connection, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL)) }
                finish(connection)
            }
            let sendNow = lock.withLock {
                if holdResponses { pendingResponses.append(send); return false }
                return true
            }
            if sendNow { send() }
            return
        }
        finish(connection)
    }
    static func response(_ body: Data = Data("{}".utf8), status: String = "200 OK", extra: String = "", includeLength: Bool = true) -> Data {
        Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nConnection: close\r\n\(includeLength ? "Content-Length: \(body.count)\r\n" : "")\(extra)\r\n".utf8) + body
    }
}
#endif
