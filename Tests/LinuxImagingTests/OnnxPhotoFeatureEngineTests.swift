#if os(Linux)
import Foundation
import JourneyCore
import XCTest

final class OnnxPhotoFeatureEngineTests: XCTestCase {
    /// A model with one ReduceMean over height and width: input pixel_values (b x 3 x h x w), output
    /// pooler_output (b x 3), the mean of each normalized colour plane.
    private static let meanModel = Data(base64Encoded: "CAhCBAoAEA06mwEKSQoMcGl4ZWxfdmFsdWVzEg1wb29sZXJfb3V0cHV0IgpSZWR1Y2VNZWFuKg0KBGF4ZXNAAkADoAEHKg8KCGtlZXBkaW1zGACgAQISAWdaKQoMcGl4ZWxfdmFsdWVzEhkKFwgBEhMKAxIBYgoCCAMKAxIBaAoDEgF3YiAKDXBvb2xlcl9vdXRwdXQSDwoNCAESCQoDEgFiCgIIAw==")!

    private func engine(_ model: OnnxPhotoFeatureEngine.Model) throws -> OnnxPhotoFeatureEngine {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mean-\(UUID().uuidString).onnx")
        try Self.meanModel.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let library = ProcessInfo.processInfo.environment["TRAILBACK_ONNXRUNTIME"].map { URL(fileURLWithPath: $0) }
        var error = ""
        guard let engine = OnnxPhotoFeatureEngine(modelURL: url, model: model, runtimeLibrary: library, error: &error) else {
            throw XCTSkip("ONNX Runtime not available (set TRAILBACK_ONNXRUNTIME to libonnxruntime.so): \(error)")
        }
        return engine
    }

    private func solid(_ r: UInt8, _ g: UInt8, _ b: UInt8, width: Int = 300, height: Int = 200) -> RasterImage {
        RasterImage(width: width, height: height, rgba: [r, g, b, 255].repeated(width * height))!
    }

    func testRunsTheModelAndScalesTheVector() throws {
        let crop = OnnxPhotoFeatureEngine.Model(name: "mean", framing: .centerCrop, mean: (0.485, 0.456, 0.406),
                                                std: (0.229, 0.224, 0.225), calibration: [])
        let engine = try engine(crop)
        let vector = try engine.vector(solid(255, 0, 0))
        XCTAssertEqual(vector.count, 3)
        // Red after ImageNet normalization: ((1 - 0.485) / 0.229, -0.456 / 0.224, -0.406 / 0.225), unit length.
        let raw: [Float] = [(1 - 0.485) / 0.229, -0.456 / 0.224, -0.406 / 0.225]
        let length = raw.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        for (got, want) in zip(vector, raw.map { $0 / length }) { XCTAssertEqual(got, want, accuracy: 1e-3) }
        XCTAssertEqual(engine.algorithm, "onnx-mean-r1-crop224")
    }

    /// The runtime's worker threads run below normal priority (nice 10), as the Mac's feature extraction runs at .utility.
    func testWorkerThreadsRunAtLowPriority() throws {
        setenv("TRAILBACK_ORT_THREADS", "3", 1)
        defer { unsetenv("TRAILBACK_ORT_THREADS") }
        let engine = try engine(.dinov2Small)
        _ = try engine.vector(solid(10, 20, 30))
        let niceValues = try FileManager.default.contentsOfDirectory(atPath: "/proc/self/task").compactMap { id -> Int? in
            guard let stat = try? String(contentsOfFile: "/proc/self/task/\(id)/stat", encoding: .utf8),
                  let close = stat.lastIndex(of: ")") else { return nil }
            let fields = stat[stat.index(after: close)...].split(separator: " ")
            return fields.count > 16 ? Int(fields[16]) : nil   // field 19, nice
        }
        XCTAssertGreaterThanOrEqual(niceValues.filter { $0 == 10 }.count, 2, "two workers of three threads: \(niceValues)")
    }

    func testCalibrationPutsDistancesOnVisionsScale() throws {
        let engine = try engine(.dinov2Small)
        XCTAssertEqual(engine.visionScaleDistance(0), 0)
        XCTAssertEqual(engine.visionScaleDistance(0.481), 0.40, accuracy: 1e-9)
        XCTAssertEqual(engine.visionScaleDistance(1.283), 0.90, accuracy: 1e-9)
        XCTAssertEqual(engine.visionScaleDistance((0.481 + 0.794) / 2), 0.50, accuracy: 1e-9)
        // Past the last point the last line carries on.
        XCTAssertGreaterThan(engine.visionScaleDistance(2), 0.90)
        XCTAssertEqual(engine.algorithm, "onnx-dinov2-small-r1-fit224")
    }

    func testFitFramingPadsWithGrey() throws {
        let engine = try engine(.dinov2Small)
        // A wide black strip: most of the 224 x 224 input is the grey ground, so the mean is lighter than black.
        let strip = try engine.vector(solid(0, 0, 0, width: 640, height: 64))
        let black = try engine.vector(solid(0, 0, 0, width: 64, height: 64))
        XCTAssertNotEqual(strip, black)
    }
}

private extension Array where Element == UInt8 {
    func repeated(_ times: Int) -> [UInt8] { Array([[UInt8]](repeating: self, count: times).joined()) }
}
#endif
