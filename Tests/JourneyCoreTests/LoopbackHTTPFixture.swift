import Foundation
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
