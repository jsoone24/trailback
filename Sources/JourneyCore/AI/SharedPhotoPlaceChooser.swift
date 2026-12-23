import Foundation
#if canImport(Vision)
import Vision
#endif

/// Asks the vision model on this Mac which of the trip's own places a received photo shows. The
/// question is closed: the photo and up to three of the traveller's photos from stays of the trip
/// (those around the time it was sent, or the closest-looking of the whole trip when nothing bounds
/// its time), and the answer is one of them or none. No open-world guess is asked
/// for and nothing leaves the Mac (Ollama on 127.0.0.1 only).
public enum SharedPhotoPlaceChooser {
    public struct Choice: Equatable, Sendable {
        /// 0-based index into the candidates, or nil when the model saw none of them.
        public let index: Int?
        public let confidence: Double
        public let model: String
    }

    public static let task = "received.place"
    /// 3: a closed `LocalAIQuestion` whose choices are the image numbers "2"…"4" (a model that answers
    /// with a bare number, as the first question asked it to, is read). The photo itself carries no
    /// context: its time and place are what was lost. Answers kept before stand (the readings file keys
    /// them by photo, candidates and model).
    public static let version = 3

    /// The question about a received photo and up to three of the traveller's photos (images 2…).
    public static func question(photo: Data, candidates: [Data]) -> LocalAIQuestion {
        let shown = Array(candidates.prefix(3))
        let choices = shown.indices.map { LocalAIChoice(id: "\($0 + 2)", label: "image \($0 + 2)") }
        return .init(task: task, version: version,
            question: "Decide whether image 1 was taken at the same place as one of the other images: the same building, room, street, shop, view or landscape,"
                + " possibly from another angle. Similar kinds of scene (any restaurant, any beach) are not the same place. If none clearly matches, answer none.",
            choices: choices, images: [photo] + shown,
            imageLine: "Image 1 is a travel photo someone else took and sent; its time and place were lost. Images 2 to \(shown.count + 1) are the traveller's own photos, each from a different stay of the same trip.")
    }

    /// The candidate a pick names (0-based), or none.
    static func choice(_ verdict: LocalAIVerdict) -> Choice {
        let index = verdict.choice.flatMap { Int($0) }.map { $0 - 2 }
        return Choice(index: index, confidence: verdict.confidence ?? 0, model: verdict.model)
    }

    /// One question to the local model. Nil when the model is unavailable or the answer cannot be read.
    public static func choose(photo: Data, candidates: [Data], model given: String? = nil, send: LocalAITransport? = nil) async throws -> Choice? {
        guard !candidates.isEmpty else { return nil }
        guard case .answered(let verdict) = try await LocalAIAsk.choose(question(photo: photo, candidates: candidates), model: given, send: send) else { return nil }
        return choice(verdict)
    }

    /// Text in the photo (signs, tickets, receipts), recognised on this Mac. Korean and English when
    /// this macOS reads them; fewer languages otherwise.
    public static func recognizeText(_ image: Data) throws -> [String] {
        #if !canImport(Vision)
        guard let engine = TextRecognitionEngines.current else { throw NativeOCRError.unavailable(String(localized: "지원되는 문자 인식 언어를 찾지 못했습니다.")) }
        let wanted = ["ko-KR", "en-US", "ja-JP", "zh-Hans", "fr-FR", "de-DE", "es-ES", "it-IT"].filter(engine.supportedLanguages().contains)
        guard let picture = RasterOps.upright(image) else { throw AIPhotoError.invalidImage }
        return try engine.recognize(picture, languages: wanted).filter { $0.confidence >= 0.3 }.map(\.text).prefix(60).map { $0 }
        #else
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        if let supported = try? request.supportedRecognitionLanguages() {
            let wanted = ["ko-KR", "en-US", "ja-JP", "zh-Hans", "fr-FR", "de-DE", "es-ES", "it-IT"].filter(supported.contains)
            if !wanted.isEmpty { request.recognitionLanguages = wanted }
        }
        try VNImageRequestHandler(data: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence >= 0.3 }.map(\.string).prefix(60).map { $0 }        #endif
    }
}


/// The local model a recovery run may ask, named so its answers can be kept per model.
public struct SharedPhotoQuestioner: Sendable {
    public let model: String
    public let ask: @Sendable (Data, [Data]) async -> SharedPhotoPlaceChooser.Choice?
    public init(model: String, ask: @escaping @Sendable (Data, [Data]) async -> SharedPhotoPlaceChooser.Choice?) {
        self.model = model; self.ask = ask
    }
    /// Asks `model` in this Mac's Ollama.
    public static func local(model: String) -> Self {
        Self(model: model) { photo, candidates in try? await SharedPhotoPlaceChooser.choose(photo: photo, candidates: candidates, model: model) }
    }
}

/// What earlier runs already read from received photos: the text recognised in each thumbnail, and
/// the model's answer for each photo, set of candidate places, model and feature algorithm. Kept in a
/// disposable file inside the library next to the features, so a whole-trip refine does not read or
/// ask about the same photo again. Deleting the file only costs time.
struct SharedPhotoReadings: Codable {
    struct Answer: Codable, Equatable { let index: Int?; let confidence: Double }
    var text: [String: [String]] = [:]
    var answers: [String: Answer] = [:]

    static func url(library: URL) -> URL {
        library.appendingPathComponent("SharedPhotoFeatures", isDirectory: true).appendingPathComponent("readings-v1.json")
    }
    static func load(_ url: URL) -> Self {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              (values.fileSize ?? 0) <= 64 * 1_048_576, let data = try? Data(contentsOf: url),
              let readings = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return readings
    }
    func save(to url: URL) {
        let folder = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? ReplaceableFile.write(data, to: url)
    }
}
