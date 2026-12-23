import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Owns one suspended, bounded loopback request. Only LibrarySession's dispatch boundary starts production calls.
/// Mutable delegate state is protected by lock; callbacks resume a waiter exactly once.
final class OllamaPreparedCall: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let contextTokenLimit = 8192
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var started = false
    private var buffer = Data()
    private var result: Result<Data, any Error>?
    private var waiter: CheckedContinuation<Data, any Error>?
    private let maximumBytes = OllamaPhotoAnalysis.maximumResponseBytes

    init(request: AIExecutionRequest, body: Data) throws {
        guard request.providerID == "ollama", request.location == .onDevice, request.isLoopback, request.endpoint.path == "/api/chat",
              request.maximumCostMicros == 0, body.count <= 3 * 1024 * 1024, AIContentDigest.sha256(body) == request.contextSHA256,
              let object = try JSONSerialization.jsonObject(with: body) as? [String: Any], object["model"] as? String == request.model,
              object["stream"] as? Bool == false, object["tools"] == nil,
              let options = object["options"] as? [String: Any], options["num_predict"] as? Int == request.maximumOutputTokens,
              options["num_ctx"] as? Int == Self.contextTokenLimit else { throw AILedgerError.requestMismatch }
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false
        configuration.urlCache = nil; configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Both photo analysis and structured chapter generation wait for the whole
        // local model response before the first byte. Cancellation and pressure checks remain active.
        let waitsForModel = request.feature == .vision ||
            (request.feature == .journal && request.templateVersion.hasPrefix("journal-chapters-"))
        configuration.timeoutIntervalForRequest = max(waitsForModel ? 300 : 30, Self.longestWaitForTests)
        configuration.timeoutIntervalForResource = max(waitsForModel ? 360 : 120, Self.longestWaitForTests + 60)
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session
        var urlRequest = URLRequest(url: request.endpoint)
        urlRequest.timeoutInterval = configuration.timeoutIntervalForRequest
        urlRequest.httpMethod = "POST"; urlRequest.httpBody = body; urlRequest.httpShouldHandleCookies = false
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        self.task = session.dataTask(with: urlRequest)
    }
    /// Tests only lengthen the waits (never shorten them), so a starved test machine cannot time a held
    /// request out before the test gets to cancel it. Zero in the app.
    nonisolated(unsafe) static var longestWaitForTests: TimeInterval = 0
    /// Synchronous by design: call immediately after the persisted claim, with no intervening actor suspension.
    func start() throws {
        let pending: URLSessionDataTask = try lock.withLock {
            guard !started, result == nil, let task else { throw AILedgerError.alreadyDispatched }
            started = true; return task
        }
        pending.resume()
    }
    func value() async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ready: Result<Data, any Error>? = lock.withLock {
                    if let result { return result }
                    guard waiter == nil else { return .failure(AILedgerError.alreadyDispatched) }
                    waiter = continuation; return nil
                }
                if let ready { continuation.resume(with: ready) }
            }
        } onCancel: { self.cancel() }
    }
    func monitoredValue(executionMode: AIResourceExecutionMode) async throws -> Data {
        let monitor = Task.detached(priority: .utility) { [self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if executionMode.shouldCancel(for: AIHostResources.current().pressure) { cancel(); return }
            }
        }
        defer { monitor.cancel() }
        return try await value()
    }
    func cancel() { finish(.failure(CancellationError())) }
    private func finish(_ outcome: Result<Data, any Error>) {
        let resources: (CheckedContinuation<Data, any Error>?, URLSessionDataTask?, URLSession?)? = lock.withLock {
            guard result == nil else { return nil }
            result = outcome
            let resources = (waiter, task, session)
            waiter = nil; task = nil; session = nil; buffer = Data()
            return resources
        }
        guard let (waiter, task, session) = resources else { return }
        task?.cancel(); session?.invalidateAndCancel()
        waiter?.resume(with: outcome)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            finish(.failure(OllamaClientError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? 0)))
            completionHandler(.cancel); return
        }
        guard response.expectedContentLength <= maximumBytes else {
            finish(.failure(AIPhotoError.invalidResponse)); completionHandler(.cancel); return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let tooLarge = lock.withLock {
            guard result == nil else { return false }
            guard data.count <= maximumBytes - buffer.count else { return true }
            buffer.append(data); return false
        }
        if tooLarge { finish(.failure(AIPhotoError.invalidResponse)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error { finish(.failure(error)) }
        else { finish(.success(lock.withLock { buffer })) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) { completionHandler(.cancelAuthenticationChallenge, nil) }
}
