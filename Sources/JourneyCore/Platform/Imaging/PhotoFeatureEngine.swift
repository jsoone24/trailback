import Foundation

/// What finds "the same scene" between two photos. On the Mac this is Apple Vision's image
/// feature print (pinned revision), called directly by the code that uses it. Elsewhere nothing
/// is built in: Windows or Linux can register an engine (for example an ONNX image model).
/// Without one, photo similarity reports itself unavailable, exactly as on a Mac whose Vision
/// lacks the pinned revision. Vectors from different engines are never compared: the engine's
/// `algorithm` names the cache file and every stored decision.
public protocol PhotoFeatureEngine: Sendable {
    /// Stable identity of the model and its preprocessing, e.g. "onnx-mobilenetv3-r1-fit224".
    var algorithm: String { get }
    /// One feature vector for an upright RGBA picture (at most 2,048 px a side).
    func vector(_ image: RasterImage) throws -> [Float]
    /// The Euclidean distance of two of its vectors on Vision's scale, which every threshold in
    /// the core is written in (same place at 0.40 or under, different at 0.90 or over).
    func visionScaleDistance(_ raw: Double) -> Double
}

public extension PhotoFeatureEngine {
    func visionScaleDistance(_ raw: Double) -> Double { raw }
}

public enum PhotoFeatureEngines {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var engine: (any PhotoFeatureEngine)?

    nonisolated(unsafe) private static var pending: (@Sendable () -> (any PhotoFeatureEngine)?)?

    public static func register(_ engine: any PhotoFeatureEngine) { lock.withLock { self.engine = engine; pending = nil } }
    /// An engine that is made when it is first asked for (loading a model takes a few hundred milliseconds, and most runs never
    /// look at a photo's features). A nil answer leaves the feature unavailable, as an engine that was never registered does.
    public static func registerLazily(_ make: @escaping @Sendable () -> (any PhotoFeatureEngine)?) { lock.withLock { pending = make } }
    public static var current: (any PhotoFeatureEngine)? {
        lock.withLock {
            if let make = pending { pending = nil; if let made = make() { engine = made } }
            return engine
        }
    }
}

/// Text recognition (OCR) off the Mac, where Vision's VNRecognizeTextRequest is missing.
/// Windows can plug in Windows.Media.Ocr and Linux Tesseract; without an engine, text
/// recognition reports itself unavailable.
public protocol TextRecognitionEngine: Sendable {
    /// Identity of the engine and version, kept with every reading.
    var revision: Int { get }
    /// BCP-47 languages this engine reads on this machine, e.g. ["ko-KR", "en-US"].
    func supportedLanguages() -> [String]
    /// Lines of text in an upright picture, with confidence (0...1) and a box normalized to the
    /// picture with the origin at the bottom left, as Vision gives it.
    func recognize(_ image: RasterImage, languages: [String]) throws -> [RecognizedTextLine]
}

public struct RecognizedTextLine: Sendable, Equatable {
    public let text: String
    public let confidence: Double
    public let x: Double, y: Double, width: Double, height: Double
    public init(text: String, confidence: Double, x: Double, y: Double, width: Double, height: Double) {
        self.text = text; self.confidence = confidence; self.x = x; self.y = y; self.width = width; self.height = height
    }
}

public enum TextRecognitionEngines {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var engine: (any TextRecognitionEngine)? = builtIn

    private static var builtIn: (any TextRecognitionEngine)? {
        #if os(Windows) && canImport(CWinOCR)
        return WindowsOCREngine.available
        #else
        return nil
        #endif
    }

    public static func register(_ engine: any TextRecognitionEngine) { lock.withLock { self.engine = engine } }
    public static var current: (any TextRecognitionEngine)? { lock.withLock { engine } }
}

#if !canImport(ImageIO)
extension RasterOps {
    /// Image bytes decoded and turned upright by their EXIF orientation, for recognition engines.
    static func upright(_ data: Data) -> RasterImage? {
        guard let source = PhotoImageSource(data: data), let image = source.image() else { return nil }
        let orientation = (source.properties()?[ImageKey.orientation] as? NSNumber)?.intValue ?? 1
        return oriented(image, orientation)
    }

    /// Grey values of a picture drawn at `width` × `height`, top row first, like drawing into a
    /// DeviceGray CGContext on the Mac.
    static func gray(_ image: RasterImage, width: Int, height: Int) -> [UInt8]? {
        let scaled = image.width == width && image.height == height ? image : resized(image, width: width, height: height)
        return scaled.flatMap(PlatformImageEncoding.gray)
    }
}
#endif
