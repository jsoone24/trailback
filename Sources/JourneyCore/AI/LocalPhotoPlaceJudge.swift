import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(Windows) && canImport(CVolumeID)
import CVolumeID
#endif

/// The local vision model on this Mac, through Ollama on 127.0.0.1 only: which model, and one closed
/// question to it (`LocalAIAsk.choose` builds every question the app asks). The request never leaves
/// this Mac: there is no proxy, cookie, cache or redirect.
public enum LocalPhotoPlaceJudge {
    public enum JudgeError: Error, Equatable { case unavailable, noVisionModel, invalidAnswer, answerLost }
    /// An answer that cannot be read, kept as the model wrote it.
    struct UnreadableAnswer: Error { let raw: String; let model: String }

    static let endpoint = URL(string: "http://127.0.0.1:11434")!

    /// Only cancellation is thrown; everything else is one of the four outcomes.
    static func outcome<Value: Sendable>(_ ask: () async throws -> (Data, String), read: (Data, String) -> Value?) async throws -> LocalAIAnswer<Value> {
        do {
            let (content, model) = try await ask()
            if let value = read(content, model) { return .answered(value) }
            return .invalid(raw: String(decoding: content, as: UTF8.self), model: model)
        } catch is CancellationError { throw CancellationError() }
        catch let error as UnreadableAnswer { return .invalid(raw: error.raw, model: error.model) }
        catch JudgeError.answerLost { return .answerLost(model: UserDefaults.standard.string(forKey: chosenModelKey).flatMap { $0.isEmpty ? nil : $0 } ?? defaultModel) }
        catch { return .notSent }
    }

    /// One question to the model on this Mac, with `images` (photo files, each sent as a small
    /// preview, the first one required) or none for a text-only question.
    static func chat(_ text: String, images: [Data], maximumTokens: Int, model given: String? = nil) async throws -> (Data, String) {
        var previews: [String] = []
        if let first = images.first {
            previews.append(try AIPhotoImage.derive(from: first).data.base64EncodedString())
            previews += images.dropFirst().compactMap { try? AIPhotoImage.derive(from: $0).data.base64EncodedString() }
        }
        let session = localSession()
        defer { session.finishTasksAndInvalidate() }
        let model: String
        if let given { model = given } else { model = try await visionModel(session) }
        var message: [String: Any] = ["role": "user", "content": text]
        if !previews.isEmpty { message["images"] = previews }
        let body: [String: Any] = ["model": model, "stream": false, "think": false, "format": "json",
            "options": ["temperature": 0, "num_predict": maximumTokens], "messages": [message]]
        var request = URLRequest(url: endpoint.appending(path: "api/chat"))
        request.httpMethod = "POST"; request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let data = try await send(request, session, limit: 256 * 1024)
        struct Envelope: Decodable { struct Message: Decodable { let content: String }; let message: Message }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
            throw UnreadableAnswer(raw: String(decoding: data.prefix(8_000), as: UTF8.self), model: model)
        }
        return (Data(envelope.message.content.utf8), model)
    }

    /// The model that reads photos by default. Another installed model is used only when the owner
    /// picks it in Settings; nothing else is chosen silently.
    public static let defaultModel = OllamaPhotoAnalysis.preferredVisionModel
    /// The owner's choice in Settings (UserDefaults). Empty means `defaultModel`.
    public static let chosenModelKey = "recall.ai.visionModel"

    /// The owner's pick when it is installed, otherwise gemma4:12b when it is installed, otherwise nothing.
    static func pick(installed: [String], chosen: String?) -> String? {
        if let chosen, !chosen.isEmpty, installed.contains(chosen) { return chosen }
        return installed.contains(defaultModel) ? defaultModel : nil
    }

    /// The model photo reading will use now. Throws `.noVisionModel` when neither the owner's pick nor
    /// gemma4:12b is installed, and `.unavailable` when Ollama is not running on this Mac.
    public static func visionModel() async throws -> String {
        #if os(Windows) && canImport(CVolumeID)
        // Windows tries a refused connection again and again: with no Ollama running every look took the whole `askSeconds`.
        // A program that listens on this computer is connected to at once, however busy it is.
        let port = UInt16(endpoint.port ?? 11434)
        if await Task.detached(operation: { cvolumeid_loopback_listening(port, 1_000) }).value == 0 { throw JudgeError.unavailable }
        #endif
        return try await within(Self.askSeconds) {
            let session = localSession()
            defer { session.finishTasksAndInvalidate() }
            return try await visionModel(session)
        }
    }

    /// How long a look at this computer's Ollama may take before it counts as not running. A refused connection
    /// answers at once on a Mac, but some systems retry it for minutes, and nothing else waits that long.
    static let askSeconds = 15.0
    private final class Once: @unchecked Sendable {
        private let lock = NSLock(); private var used = false
        func first() -> Bool { lock.lock(); defer { lock.unlock() }; if used { return false }; used = true; return true }
    }
    private static func within<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            let task = Task {
                do { let value = try await work(); if once.first() { continuation.resume(returning: value) } }
                catch { if once.first() { continuation.resume(throwing: error) } }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if once.first() { task.cancel(); continuation.resume(throwing: JudgeError.unavailable) }
            }
        }
    }

    /// Image-reading models installed in this Mac's Ollama, for the Settings picker.
    public static func installedVisionModels() async throws -> [String] {
        try await within(Self.askSeconds) {
            let session = localSession()
            defer { session.finishTasksAndInvalidate() }
            return try await installedVisionModels(session)
        }
    }

    private static func visionModel(_ session: URLSession) async throws -> String {
        let installed = try await installedVisionModels(session)
        guard let chosen = pick(installed: installed, chosen: UserDefaults.standard.string(forKey: chosenModelKey)) else {
            throw JudgeError.noVisionModel
        }
        return chosen
    }

    private static func installedVisionModels(_ session: URLSession) async throws -> [String] {
        struct Tags: Decodable { struct Model: Decodable { let name: String; let capabilities: [String]?; let remote_host: String? }; let models: [Model] }
        let data = try await send(URLRequest(url: endpoint.appending(path: "api/tags")), session, limit: 2 * 1024 * 1024)
        guard let tags = try? JSONDecoder().decode(Tags.self, from: data) else { throw JudgeError.unavailable }
        // A model that forwards to another host is not local and is never used.
        return tags.models.filter { ($0.remote_host ?? "").isEmpty && ($0.capabilities ?? []).contains("vision") }.map(\.name)
    }

    private static func localSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false
        configuration.urlCache = nil; configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 180; configuration.timeoutIntervalForResource = 240
        return URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }

    private static func send(_ request: URLRequest, _ session: URLSession, limit: Int) async throws -> Data {
        guard let host = request.url?.host, host == "127.0.0.1" else { throw JudgeError.unavailable }
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= limit else { throw JudgeError.unavailable }
            return data
        } catch is CancellationError { throw CancellationError() }
        catch let error as JudgeError { throw error }
        catch { throw sent(request, failedWith: error) ? JudgeError.answerLost : JudgeError.unavailable }
    }

    /// Whether a failed request had already gone to the model: a question (POST) that failed for
    /// any reason other than not reaching Ollama at all.
    static func sent(_ request: URLRequest, failedWith error: any Error) -> Bool {
        guard request.httpMethod == "POST" else { return false }
        let unreachable: Set<URLError.Code> = [.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet, .badURL, .unsupportedURL]
        return !((error as? URLError).map { unreachable.contains($0.code) } ?? false)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    }
}
