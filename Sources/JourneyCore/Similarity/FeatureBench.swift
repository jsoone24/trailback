#if !canImport(Vision)
import Foundation
#if os(Windows)
import WinSDK
#endif

/// Process CPU time in seconds. MSVC clock() is wall time, so Windows asks the process times.
private func processCPUSeconds() -> Double {
    #if os(Windows)
    var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
    guard GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel, &user) else { return 0 }
    func ticks(_ t: FILETIME) -> Double { Double((UInt64(t.dwHighDateTime) << 32) | UInt64(t.dwLowDateTime)) / 1e7 }
    return ticks(kernel) + ticks(user)
    #else
    return Double(clock()) / Double(CLOCKS_PER_SEC)
    #endif
}

/// A timing of the photo-similarity engine on a folder of cached previews (JPEG, at most 640 px), the same path
/// the app takes for each photo. `trailbackd` runs it when TRAILBACK_BENCH_FEATURES names the folder.
public enum FeatureBench {
    public static func run(folder: URL, limit: Int = 2_000) -> String {
        guard PhotoFeatureEngines.current != nil else { return "no feature engine (model or ONNX Runtime missing)" }
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["jpg", "jpeg"].contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }.prefix(limit)
        guard !files.isEmpty else { return "no JPEG files in \(folder.path)" }
        let wallStart = Date(), cpuStart = processCPUSeconds()
        var done = 0, failed = 0
        for file in files {
            guard let data = try? Data(contentsOf: file) else { failed += 1; continue }
            if (try? NativePhotoFeaturePrint(cachedJPEG: data)) != nil { done += 1 } else { failed += 1 }
        }
        let wall = Date().timeIntervalSince(wallStart)
        let cpu = processCPUSeconds() - cpuStart
        let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
        var peak = ""
        #if os(Linux)
        if let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8),
           let line = status.split(separator: "\n").first(where: { $0.hasPrefix("VmHWM:") }) { peak = " peakMemory=\(line.dropFirst(6).trimmingCharacters(in: .whitespaces))" }
        #endif
        return String(format: "photos=%d failed=%d wall=%.2fs perPhoto=%.1fms cpu=%.2fs cpuOfAllCores=%.0f%% cores=%.0f", done, failed, wall,
                      done > 0 ? wall / Double(done) * 1000 : 0, cpu, wall > 0 ? cpu / wall / cores * 100 : 0, cores) + peak
    }
}
extension FeatureBench {
    /// The same photos at several input sizes, each compared with the first size's answers (put 224 first): the rank
    /// correlation of pair distances, how often the same / unsure / different verdict (0.40, 0.90 on Vision's scale) is the
    /// same, as the engine's own scale and refitted by quantile, and how often the nearest photo is the same one.
    /// Numbers only; nothing is written. `engineFor` makes the engine for one size (nil when that size cannot run).
    public static func sweep(folder: URL, sides: [Int], limit: Int = 1_000, engineFor: (Int) -> (any PhotoFeatureEngine)?) -> String {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["jpg", "jpeg"].contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }.prefix(limit)
        guard files.count >= 3, !sides.isEmpty else { return "need at least 3 JPEG files and one size in \(folder.path)" }
        var images: [RasterImage] = []
        for file in files {
            guard let data = try? Data(contentsOf: file), let source = PhotoImageSource(data: data), let image = source.image() else { continue }
            let orientation = (source.properties()?[ImageKey.orientation] as? NSNumber)?.intValue ?? 1
            var upright = RasterOps.oriented(image, (1...8).contains(orientation) ? orientation : 1)
            // Like the app's cached previews: at most 640 px on the long side.
            let longest = max(upright.width, upright.height)
            if longest > 640, let small = RasterOps.resized(upright, width: max(1, upright.width * 640 / longest), height: max(1, upright.height * 640 / longest)) { upright = small }
            images.append(upright)
        }
        let n = images.count
        guard n >= 3 else { return "only \(n) photos could be read" }
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) }
        var pairs: [(Int, Int)] = (0..<min(20_000, n * 20)).map { _ in let a = next() % n; return (a, (a + 1 + next() % (n - 1)) % n) }
        pairs += (0..<(n - 1)).map { ($0, $0 + 1) }
        func distance(_ a: [Float], _ b: [Float]) -> Double { var t: Float = 0; for k in a.indices { let d = a[k] - b[k]; t += d * d }; return Double(t).squareRoot() }
        func verdict(_ v: Double) -> Int { v <= 0.40 ? 0 : (v >= 0.90 ? 2 : 1) }
        func ranks(_ x: [Double]) -> [Double] {
            let order = x.indices.sorted { x[$0] < x[$1] }; var r = [Double](repeating: 0, count: x.count)
            for (position, index) in order.enumerated() { r[index] = Double(position) }; return r
        }
        var lines = ["\(n) photos, \(pairs.count) pairs; reference = \(sides[0])", "size  ms/photo  rank-corr  verdict-same(engine scale)  verdict-same(refit)  nearest-same"]
        var reference: (raw: [Double], scaled: [Double], nearest: [Int], sortedRaw: [Double], engine: any PhotoFeatureEngine)?
        for side in sides {
            guard let engine = engineFor(side) else { lines.append(String(format: "%4d  unavailable (model or size not accepted)", side)); continue }
            let start = Date()
            var vectors: [[Float]] = []
            for image in images { guard let v = try? engine.vector(image) else { lines.append(String(format: "%4d  a photo failed (a model with a fixed input size, 224, cannot run other sizes)", side)); vectors = []; break }; vectors.append(v) }
            guard vectors.count == n else { continue }
            let ms = Date().timeIntervalSince(start) / Double(n) * 1000
            let raw = pairs.map { distance(vectors[$0.0], vectors[$0.1]) }
            let scaled = raw.map { engine.visionScaleDistance($0) }
            var nearest = [Int](repeating: 0, count: n)
            for a in 0..<n { var best = Double.infinity; for b in 0..<n where b != a { let d = distance(vectors[a], vectors[b]); if d < best { best = d; nearest[a] = b } } }
            if reference == nil { reference = (raw, scaled, nearest, raw.sorted(), engine) }
            guard let ref = reference else { continue }
            let (r1, r2) = (ranks(raw), ranks(ref.raw)); let m = Double(raw.count)
            let mean = (m - 1) / 2; var cov = 0.0, v1 = 0.0, v2 = 0.0
            for k in raw.indices { cov += (r1[k] - mean) * (r2[k] - mean); v1 += (r1[k] - mean) * (r1[k] - mean); v2 += (r2[k] - mean) * (r2[k] - mean) }
            let corr = v1 > 0 && v2 > 0 ? cov / (v1 * v2).squareRoot() : 0
            let sameScale = Double(raw.indices.filter { verdict(scaled[$0]) == verdict(ref.scaled[$0]) }.count) / m
            let refit = r1.map { ref.engine.visionScaleDistance(ref.sortedRaw[min(ref.sortedRaw.count - 1, Int($0))]) }
            let sameRefit = Double(raw.indices.filter { verdict(refit[$0]) == verdict(ref.scaled[$0]) }.count) / m
            let nn = Double((0..<n).filter { nearest[$0] == ref.nearest[$0] }.count) / Double(n)
            lines.append(String(format: "%4d  %7.1f  %9.4f  %26.4f  %19.4f  %12.4f", side, ms, corr, sameScale, sameRefit, nn))
        }
        return lines.joined(separator: "\n")
    }
}
#endif
