import Foundation
#if canImport(Vision)
import Vision
import ImageIO
import UniformTypeIdentifiers

/// Actor-confined native observation. Never send Vision objects between executors.
/// This represents visual similarity only; it cannot label a scene or supply photo metadata.
struct NativePhotoFeaturePrint {
    static let algorithm = "apple-vision-feature-print-revision2-scale-fit-v1"
    static let revision = VNGenerateImageFeaturePrintRequestRevision2
    private let observation: VNFeaturePrintObservation

    init(cachedJPEG: Data) throws {
        try Task.checkCancellation()
        guard !cachedJPEG.isEmpty, cachedJPEG.count <= 2_097_152,
              let source = CGImageSourceCreateWithData(cachedJPEG as CFData, [kCGImageSourceShouldCache:false] as CFDictionary),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatusAtIndex(source,0) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              (1...640).contains(width), (1...640).contains(height),
              let orientation = CGImagePropertyOrientation(rawValue:(properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1),
              let image = CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary),
              image.width == width, image.height == height else { throw Self.invalid() }
        let request = VNGenerateImageFeaturePrintRequest()
        guard VNGenerateImageFeaturePrintRequest.supportedRevisions.contains(Self.revision) else { throw Self.unavailable() }
        request.revision = Self.revision
        request.imageCropAndScaleOption = .scaleFit
        try Task.checkCancellation()
        do { try VNImageRequestHandler(cgImage:image,orientation:orientation).perform([request]) }
        catch { try Task.checkCancellation(); throw Self.unavailable() }
        try Task.checkCancellation()
        guard let result = request.results?.first else { throw Self.unavailable() }
        try Self.validate(result)
        observation = result
    }
    /// Secure framework archive of a derived feature, not the image pixels or original metadata.
    init(archivedFeature: Data) throws {
        try Task.checkCancellation()
        guard !archivedFeature.isEmpty, archivedFeature.count <= 65_536,
              let value = try? NSKeyedUnarchiver.unarchivedObject(ofClass:VNFeaturePrintObservation.self,from:archivedFeature) else { throw Self.invalid() }
        try Self.validate(value)
        try Task.checkCancellation()
        observation = value
    }
    func archive() throws -> Data {
        try Task.checkCancellation()
        let data = try NSKeyedArchiver.archivedData(withRootObject:observation,requiringSecureCoding:true)
        guard data.count <= 65_536 else { throw Self.invalid() }
        try Task.checkCancellation()
        return data
    }
    /// Ordering distance, never probability/confidence or proof of a shared time/place.
    func distance(to other: Self) throws -> Float {
        try Task.checkCancellation()
        guard observation.elementCount == other.observation.elementCount else { throw Self.invalid() }
        var distance: Float = 0
        try observation.computeDistance(&distance,to:other.observation)
        try Task.checkCancellation()
        guard distance.isFinite, distance >= 0 else { throw Self.invalid() }
        return distance
    }
    private static func validate(_ value: VNFeaturePrintObservation) throws {
        guard value.requestRevision == revision, value.elementType == .float,
              (1...4096).contains(value.elementCount), value.data.count == value.elementCount * MemoryLayout<Float>.size else { throw invalid() }
        let finite = value.data.withUnsafeBytes { bytes in
            (0..<value.elementCount).allSatisfy { bytes.loadUnaligned(fromByteOffset:$0*4,as:Float.self).isFinite }
        }
        guard finite else { throw invalid() }
    }
    private static func invalid() -> LibraryError { .temporal(String(localized: "저장된 미리보기나 사진 유사도 특징의 형식·크기를 확인하지 못했습니다. 원본과 기존 기록은 유지됩니다.")) }
    private static func unavailable() -> LibraryError { .temporal(String(localized: "이 Mac에서 비슷한 사진 비교를 실행하지 못했습니다. 원래 사진·시각·위치는 바꾸지 않았습니다.")) }
}
#else

/// Off the Mac: the registered `PhotoFeatureEngine`'s vector for a cached JPEG preview, with the
/// same input checks. Without an engine it reports itself unavailable, as a Mac without the
/// pinned Vision revision does. Archives from Vision cannot be read here and are refused as invalid.
struct NativePhotoFeaturePrint {
    static var algorithm: String { PhotoFeatureEngines.current?.algorithm ?? "no-feature-engine" }
    static let revision = 1
    private static let magic = Data("JPF1".utf8)
    private let algorithm: String
    private let values: [Float]

    init(cachedJPEG: Data) throws {
        try Task.checkCancellation()
        guard !cachedJPEG.isEmpty, cachedJPEG.count <= 2_097_152,
              let source = PhotoImageSource(data: cachedJPEG), source.typeIdentifier == ImageTypeID.jpeg,
              let properties = source.properties(),
              let width = (properties[ImageKey.pixelWidth] as? NSNumber)?.intValue,
              let height = (properties[ImageKey.pixelHeight] as? NSNumber)?.intValue,
              (1...640).contains(width), (1...640).contains(height),
              let image = source.image(), image.width == width, image.height == height else { throw Self.invalid() }
        let orientation = (properties[ImageKey.orientation] as? NSNumber)?.intValue ?? 1
        guard (1...8).contains(orientation) else { throw Self.invalid() }
        guard let engine = PhotoFeatureEngines.current else { throw Self.unavailable() }
        try Task.checkCancellation()
        let vector: [Float]
        do { vector = try engine.vector(RasterOps.oriented(image, orientation)) }
        catch { try Task.checkCancellation(); throw Self.unavailable() }
        try Task.checkCancellation()
        guard (1...4096).contains(vector.count), vector.allSatisfy(\.isFinite) else { throw Self.invalid() }
        algorithm = engine.algorithm
        values = vector
    }

    /// "JPF1", the engine's algorithm (UTF-8, length-prefixed), then little-endian floats.
    init(archivedFeature: Data) throws {
        try Task.checkCancellation()
        let bytes = [UInt8](archivedFeature)
        guard !bytes.isEmpty, bytes.count <= 65_536, bytes.starts(with: Self.magic), bytes.count >= 6 else { throw Self.invalid() }
        let nameLength = Int(bytes[4]) | Int(bytes[5]) << 8
        let floatsStart = 6 + nameLength
        guard floatsStart <= bytes.count, (bytes.count - floatsStart) % 4 == 0 else { throw Self.invalid() }
        let name = String(decoding: bytes[6..<floatsStart], as: UTF8.self)
        guard name == Self.algorithm else { throw Self.invalid() }
        var vector: [Float] = []
        var index = floatsStart
        while index < bytes.count {
            let bits = UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8 | UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24
            vector.append(Float(bitPattern: bits))
            index += 4
        }
        guard (1...4096).contains(vector.count), vector.allSatisfy(\.isFinite) else { throw Self.invalid() }
        algorithm = name
        values = vector
    }

    func archive() throws -> Data {
        try Task.checkCancellation()
        let name = Array(algorithm.utf8)
        guard name.count <= 0xFFFF else { throw Self.invalid() }
        var data = Self.magic
        data.append(contentsOf: [UInt8(name.count & 0xFF), UInt8(name.count >> 8)] + name)
        for value in values {
            let bits = value.bitPattern
            data.append(contentsOf: [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24)])
        }
        guard data.count <= 65_536 else { throw Self.invalid() }
        return data
    }

    /// Euclidean distance on Vision's scale (the engine's calibration), as Vision's feature print distance is.
    func distance(to other: Self) throws -> Float {
        try Task.checkCancellation()
        guard algorithm == other.algorithm, values.count == other.values.count else { throw Self.invalid() }
        var sum: Float = 0
        for index in values.indices {
            let difference = values[index] - other.values[index]
            sum += difference * difference
        }
        let raw = Double(sum.squareRoot())
        let distance = Float(PhotoFeatureEngines.current?.visionScaleDistance(raw) ?? raw)
        guard distance.isFinite, distance >= 0 else { throw Self.invalid() }
        return distance
    }

    private static func invalid() -> LibraryError { .temporal(String(localized: "저장된 미리보기나 사진 유사도 특징의 형식·크기를 확인하지 못했습니다. 원본과 기존 기록은 유지됩니다.")) }
    private static func unavailable() -> LibraryError { .temporal(String(localized: "이 Mac에서 비슷한 사진 비교를 실행하지 못했습니다. 원래 사진·시각·위치는 바꾸지 않았습니다.")) }
}
#endif
