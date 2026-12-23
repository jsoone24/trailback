import Foundation
#if canImport(Vision)
import Vision

/// On-device framework adapter. It never opens an endpoint or contacts Ollama.
public enum NativeOCRRecognizer {
    /// The languages the engine on this machine reads.
    public static func supportedLanguages() -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? []
    }
    public static func currentConfiguration() throws -> NativeOCRConfiguration {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let supported = try request.supportedRecognitionLanguages()
        let selected = ["ko-KR", "en-US"].filter(supported.contains)
        guard !selected.isEmpty else { throw NativeOCRError.unavailable(String(localized: "지원되는 문자 인식 언어를 찾지 못했습니다.")) }
        return try NativeOCRConfiguration(revision: request.revision, languages: selected)
    }

    static func recognize(_ image: Data, configuration: NativeOCRConfiguration) async throws -> NativeOCRReading {
        guard !image.isEmpty, image.count <= 2 * 1024 * 1024 else { throw NativeOCRError.invalidInput }
        let worker = NativeOCRWorker()
        // Vision reads synchronously and waits inside for its own work: on a Swift concurrency thread,
        // several reads at once held every thread of that pool, and Vision, the timeout and anything
        // else async (a trip being opened) waited for one another without end. The reads run on
        // threads of their own instead, `workers` at a time, and the timeout is a dispatch timer.
        let timeout = DispatchWorkItem { worker.cancel(timedOut: true) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 120, execute: timeout)
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                readers.addOperation { continuation.resume(with: Result { try worker.run(image, configuration: configuration) }) }
            }
        } onCancel: { worker.cancel() }
    }

    /// The threads the reads run on, off the Swift concurrency pool.
    private static let readers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "journey.ocr.vision"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = RoutingTuning.workers
        return queue
    }()
}

/// The lock protects request publication/cancellation; Vision's cancel API interrupts the executing request.
private final class NativeOCRWorker: @unchecked Sendable {
    private let lock = NSLock()
    private var request: VNRecognizeTextRequest?
    private var cancelled = false
    private var timedOut = false

    func cancel(timedOut: Bool = false) {
        lock.lock(); cancelled = true; self.timedOut = self.timedOut || timedOut; let running = request; lock.unlock()
        running?.cancel()
    }
    private func checkCancellation() throws {
        lock.lock(); let stopped = cancelled, timeout = timedOut; lock.unlock()
        if timeout { throw NativeOCRError.unavailable(String(localized: "시간이 오래 걸려 글자 대조를 중단했습니다. 새 요청으로 다시 시도하세요.")) }
        if stopped { throw CancellationError() }
    }
    func run(_ image: Data, configuration: NativeOCRConfiguration) throws -> NativeOCRReading {
        try checkCancellation()
        let request = VNRecognizeTextRequest()
        request.revision = configuration.revision; request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false; request.automaticallyDetectsLanguage = false
        request.minimumTextHeight = NativeOCRConfiguration.minimumTextHeight
        let supported = try request.supportedRecognitionLanguages()
        guard configuration.languages.allSatisfy(supported.contains) else { throw NativeOCRError.invalidInput }
        request.recognitionLanguages = configuration.languages
        lock.lock(); self.request = request; lock.unlock()
        defer { lock.lock(); self.request = nil; lock.unlock() }
        do {
            try checkCancellation()
            try VNImageRequestHandler(data: image).perform([request])
            try checkCancellation()
        } catch {
            try checkCancellation()
            throw NativeOCRError.unavailable(String(localized: "문자 인식 엔진의 처리를 마치지 못했습니다."))
        }
        let readings = request.results ?? []
        var observations: [NativeOCRObservation] = [], omitted = max(0, readings.count - NativeOCRConfiguration.maximumObservations), bytes = 0
        for (order, observation) in readings.prefix(NativeOCRConfiguration.maximumObservations).enumerated() {
            guard let value = observation.topCandidates(1).first else { omitted += 1; continue }
            let box = observation.boundingBox
            guard bytes + value.string.utf8.count <= NativeOCRConfiguration.maximumTextBytes,
                  let bounded = try? NativeOCRObservation(order: order, text: value.string, confidence: Double(value.confidence),
                    x: box.minX, y: box.minY, width: box.width, height: box.height) else { omitted += 1; continue }
            observations.append(bounded); bytes += value.string.utf8.count
        }
        return try NativeOCRReading(imageSHA256: AIContentDigest.sha256(image), configuration: configuration, observations: observations, omittedCount: omitted, failure: nil)
    }
}
#else

/// Off the Mac: the registered `TextRecognitionEngine` with the same limits as Vision's reading.
/// Without an engine, text recognition reports itself unavailable.
public enum NativeOCRRecognizer {
    /// The languages the engine on this machine reads (Tesseract: the traineddata installed; Windows: the language packs).
    public static func supportedLanguages() -> [String] { TextRecognitionEngines.current?.supportedLanguages() ?? [] }
    public static func currentConfiguration() throws -> NativeOCRConfiguration {
        guard let engine = TextRecognitionEngines.current else {
            throw NativeOCRError.unavailable(String(localized: "지원되는 문자 인식 언어를 찾지 못했습니다."))
        }
        let selected = ["ko-KR", "en-US"].filter(engine.supportedLanguages().contains)
        guard !selected.isEmpty else { throw NativeOCRError.unavailable(String(localized: "지원되는 문자 인식 언어를 찾지 못했습니다.")) }
        return try NativeOCRConfiguration(revision: engine.revision, languages: selected)
    }

    static func recognize(_ image: Data, configuration: NativeOCRConfiguration) async throws -> NativeOCRReading {
        guard !image.isEmpty, image.count <= 2 * 1024 * 1024 else { throw NativeOCRError.invalidInput }
        guard let engine = TextRecognitionEngines.current, engine.revision == configuration.revision,
              configuration.languages.allSatisfy(engine.supportedLanguages().contains) else { throw NativeOCRError.invalidInput }
        try Task.checkCancellation()
        guard let picture = RasterOps.upright(image) else { throw NativeOCRError.invalidInput }
        let readings: [RecognizedTextLine]
        do { readings = try engine.recognize(picture, languages: configuration.languages) }
        catch {
            try Task.checkCancellation()
            throw NativeOCRError.unavailable(String(localized: "문자 인식 엔진의 처리를 마치지 못했습니다."))
        }
        try Task.checkCancellation()
        var observations: [NativeOCRObservation] = [], omitted = max(0, readings.count - NativeOCRConfiguration.maximumObservations), bytes = 0
        for (order, value) in readings.prefix(NativeOCRConfiguration.maximumObservations).enumerated() {
            guard value.height >= Double(NativeOCRConfiguration.minimumTextHeight),
                  bytes + value.text.utf8.count <= NativeOCRConfiguration.maximumTextBytes,
                  let bounded = try? NativeOCRObservation(order: order, text: value.text, confidence: value.confidence,
                    x: value.x, y: value.y, width: value.width, height: value.height) else { omitted += 1; continue }
            observations.append(bounded); bytes += value.text.utf8.count
        }
        return try NativeOCRReading(imageSHA256: AIContentDigest.sha256(image), configuration: configuration, observations: observations, omittedCount: omitted, failure: nil)
    }
}
#endif
