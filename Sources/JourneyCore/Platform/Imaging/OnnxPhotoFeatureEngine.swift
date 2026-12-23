#if canImport(COnnx)
import COnnx
import Foundation

/// Photo features from an ONNX image model on Windows and Linux, where the Mac uses Vision's
/// feature print. The model and ONNX Runtime ship with the app; when either is missing, photo
/// similarity stays unavailable.
///
/// The model's vector is unit length. Its Euclidean distances are put on Vision's scale (same
/// place at 0.40 or under, different at 0.90 or over) by `calibration`: a few raw distances
/// and the Vision distances they correspond to, measured on the same photos
/// (quantile matching). The model itself is used as published.
public final class OnnxPhotoFeatureEngine: PhotoFeatureEngine, @unchecked Sendable {
    public enum Framing: String, Sendable {
        /// Shorter side to 256, then the middle 224 x 224 (how DINOv2 and most models were trained).
        case centerCrop = "crop224"
        /// The whole picture scaled into 224 x 224 on a grey ground, like Vision's scale-fit.
        case fit = "fit224"
    }

    public struct Model: Sendable {
        public let name: String
        public let framing: Framing
        public let mean: (Float, Float, Float)
        public let std: (Float, Float, Float)
        /// Raw distance -> Vision distance, rising, starting at (0, 0); straight lines in between and
        /// the last line carried on past the last point.
        public let calibration: [(raw: Double, vision: Double)]
        public init(name: String, framing: Framing, mean: (Float, Float, Float), std: (Float, Float, Float),
                    calibration: [(raw: Double, vision: Double)]) {
            self.name = name; self.framing = framing; self.mean = mean; self.std = std; self.calibration = calibration
        }
        /// DINOv2 ViT-S/14 (Apache-2.0), ImageNet normalization, whole picture fitted in 224 x 224.
        /// Calibrated on 2,000 previews: Vision 0.25 / 0.40 / 0.60 / 0.90 fell at raw
        /// 0.290 / 0.481 / 0.794 / 1.283; 85% of same / unsure / different verdicts agreed, with no
        /// same-for-different swaps.
        public static let dinov2Small = Model(name: "dinov2-small", framing: .fit, mean: (0.485, 0.456, 0.406),
                                              std: (0.229, 0.224, 0.225),
                                              calibration: [(0, 0), (0.290, 0.25), (0.481, 0.40), (0.794, 0.60), (1.283, 0.90)])
        /// The same model with int8 weights (onnx-community/dinov2-small, model_quantized.onnx, 24 MB),
        /// the one the apps ship. Its distances were matched to the full model's on 928 photos
        /// (8,778 pairs): 95.5% of nearby and 97.9% of random verdicts agree, no swaps.
        public static let dinov2SmallInt8 = Model(name: "dinov2-small-int8", framing: .fit, mean: (0.485, 0.456, 0.406),
                                                  std: (0.229, 0.224, 0.225),
                                                  calibration: [(0, 0), (0.321, 0.25), (0.501, 0.40), (0.796, 0.60), (1.280, 0.90)])
    }

    public let model: Model
    private let handle: OpaquePointer
    /// The square the picture is framed into. 224 is what the shipped model and its calibration are for;
    /// other sizes (multiples of 14) are for measuring a smaller input and need a model with a free input size.
    public let side: Int
    public static let defaultSide = 224

    public var algorithm: String { "onnx-\(model.name)-r1-\(model.framing.rawValue)" + (side == Self.defaultSide ? "" : "-s\(side)") }

    public func visionScaleDistance(_ raw: Double) -> Double {
        let points = model.calibration
        guard points.count >= 2, raw.isFinite, raw > 0 else { return max(0, raw) }
        var index = 1
        while index < points.count - 1, raw > points[index].raw { index += 1 }
        let (a, b) = (points[index - 1], points[index])
        guard b.raw > a.raw else { return b.vision }
        return a.vision + (raw - a.raw) * (b.vision - a.vision) / (b.raw - a.raw)
    }

    /// Loads the model file; nil (with the reason in `error`) when ONNX Runtime or the model is missing.
    public init?(modelURL: URL, model: Model, runtimeLibrary: URL? = nil, side: Int = OnnxPhotoFeatureEngine.defaultSide, error: inout String) {
        guard side >= 14, side <= 448, side % 14 == 0 else { error = "input size must be a multiple of 14"; return nil }
        var message = [CChar](repeating: 0, count: 512)
        let opened = modelURL.withUnsafeFileSystemRepresentation { path -> OpaquePointer? in
            guard let path else { return nil }
            if let runtimeLibrary {
                return runtimeLibrary.withUnsafeFileSystemRepresentation { conort_open($0, path, &message, Int32(message.count)) }
            }
            return conort_open(nil, path, &message, Int32(message.count))
        }
        guard let opened else { error = String(cString: message); return nil }
        handle = opened
        self.model = model
        self.side = side
    }

    deinit { conort_close(handle) }

    public func vector(_ image: RasterImage) throws -> [Float] {
        guard let framed = Self.frame(image, model.framing, side: side) else { throw LibraryError.temporal("photo framing failed") }
        let input = Self.planar(framed, mean: model.mean, std: model.std)
        var out = [Float](repeating: 0, count: 4096)
        let count = input.withUnsafeBufferPointer { pixels in
            out.withUnsafeMutableBufferPointer { conort_embed(handle, pixels.baseAddress, Int32(side), Int32(side), $0.baseAddress, Int32($0.count)) }
        }
        guard count > 0 else { throw LibraryError.temporal("photo feature model failed") }
        var vector = Array(out[0..<Int(count)])
        let length = vector.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        guard length.isFinite, length > 0 else { throw LibraryError.temporal("photo feature model gave no vector") }
        for index in vector.indices { vector[index] /= length }
        return vector
    }

    /// The picture as the model wants it: 224 x 224 RGBA.
    static func frame(_ image: RasterImage, _ framing: Framing, side: Int = OnnxPhotoFeatureEngine.defaultSide) -> RasterImage? {
        switch framing {
        case .centerCrop:
            let shorter = min(image.width, image.height)
            let factor = Double(side) * 256.0 / 224.0 / Double(shorter)
            let width = max(side, Int((Double(image.width) * factor).rounded()))
            let height = max(side, Int((Double(image.height) * factor).rounded()))
            guard let scaled = RasterOps.resized(image, width: width, height: height) else { return nil }
            let left = (width - side) / 2, top = (height - side) / 2
            var rgba = [UInt8](repeating: 0, count: side * side * 4)
            for row in 0..<side {
                let from = ((top + row) * width + left) * 4
                rgba.replaceSubrange(row * side * 4..<(row + 1) * side * 4, with: scaled.rgba[from..<from + side * 4])
            }
            return RasterImage(width: side, height: side, rgba: rgba)
        case .fit:
            let factor = Double(side) / Double(max(image.width, image.height))
            let width = max(1, Int((Double(image.width) * factor).rounded()))
            let height = max(1, Int((Double(image.height) * factor).rounded()))
            guard let scaled = RasterOps.resized(image, width: width, height: height) else { return nil }
            var rgba = [UInt8](repeating: 0, count: side * side * 4)
            for pixel in 0..<(side * side) { rgba[pixel * 4] = 124; rgba[pixel * 4 + 1] = 116; rgba[pixel * 4 + 2] = 104; rgba[pixel * 4 + 3] = 255 }
            let left = (side - width) / 2, top = (side - height) / 2
            for row in 0..<height {
                let from = row * width * 4, to = ((top + row) * side + left) * 4
                rgba.replaceSubrange(to..<to + width * 4, with: scaled.rgba[from..<from + width * 4])
            }
            return RasterImage(width: side, height: side, rgba: rgba)
        }
    }

    /// RGBA bytes as normalized planar floats (R plane, G plane, B plane).
    static func planar(_ image: RasterImage, mean: (Float, Float, Float), std: (Float, Float, Float)) -> [Float] {
        let count = image.width * image.height
        var out = [Float](repeating: 0, count: count * 3)
        for pixel in 0..<count {
            out[pixel] = (Float(image.rgba[pixel * 4]) / 255 - mean.0) / std.0
            out[count + pixel] = (Float(image.rgba[pixel * 4 + 1]) / 255 - mean.1) / std.1
            out[2 * count + pixel] = (Float(image.rgba[pixel * 4 + 2]) / 255 - mean.2) / std.2
        }
        return out
    }
}
#endif
