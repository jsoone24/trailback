import Foundation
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
