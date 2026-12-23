import Foundation

/// What a DNG keeps besides JPEG previews: uncompressed 8-bit RGB previews and uncompressed
/// Bayer (CFA) sensor data. Some phones write only these, so off the Mac (where ImageIO renders
/// RAW itself) they are the only way to a picture. The sensor data is rendered at half size,
/// one pixel for each 2 x 2 block: black and white levels, the camera's white balance
/// (AsShotNeutral), its colour matrix into sRGB, and the sRGB curve.
enum RawDNG {
    struct IFD {
        var tags: [Int: [Double]] = [:]
        func first(_ tag: Int) -> Int? { tags[tag]?.first.map { Int($0) } }
        var width: Int { first(256) ?? 0 }
        var height: Int { first(257) ?? 0 }
        var compression: Int { first(259) ?? 1 }
        var photometric: Int { first(262) ?? -1 }
        var bitsPerSample: Int { first(258) ?? 1 }
        var samplesPerPixel: Int { first(277) ?? 1 }
        var planar: Int { first(284) ?? 1 }
        var strips: [(offset: Int, count: Int)] {
            guard let offsets = tags[273], let counts = tags[279], offsets.count == counts.count else { return [] }
            return zip(offsets, counts).map { (Int($0), Int($1)) }
        }
        var rowsPerStrip: Int { first(278) ?? height }
        var isRGBPreview: Bool { compression == 1 && photometric == 2 && bitsPerSample == 8 && samplesPerPixel == 3 && planar == 1 }
        var isCFA: Bool { compression == 1 && photometric == 32803 && (bitsPerSample == 16 || bitsPerSample == 8) && samplesPerPixel == 1 && tags[322] == nil }
    }

    /// Every IFD of a little- or big-endian TIFF, IFD0's chain and its SubIFDs, at most 32.
    static func ifds(_ b: UnsafeBufferPointer<UInt8>) -> [IFD] {
        guard b.count >= 8, (b[0] == 0x49 && b[1] == 0x49) || (b[0] == 0x4D && b[1] == 0x4D) else { return [] }
        let little = b[0] == 0x49
        func u16(_ o: Int) -> Int? { o >= 0 && o + 2 <= b.count ? (little ? Int(b[o]) | Int(b[o + 1]) << 8 : Int(b[o]) << 8 | Int(b[o + 1])) : nil }
        func u32(_ o: Int) -> Int? { guard let a = u16(o), let c = u16(o + 2) else { return nil }; return little ? a | c << 16 : a << 16 | c }
        guard u16(2) == 42, let first = u32(4) else { return [] }
        var queue = [first], seen = Set<Int>(), result: [IFD] = []
        while let offset = queue.first, result.count < 32 {
            queue.removeFirst()
            guard offset > 0, seen.insert(offset).inserted, let count = u16(offset), count < 1000 else { continue }
            var ifd = IFD()
            for index in 0..<count {
                let entry = offset + 2 + 12 * index
                guard let tag = u16(entry), let type = u16(entry + 2), let n = u32(entry + 4), n > 0, n < 1_000_000 else { continue }
                let size = [1: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8][type] ?? 0
                guard size > 0 else { continue }
                guard let base = n * size <= 4 ? entry + 8 : u32(entry + 8) else { continue }
                var values: [Double] = []
                values.reserveCapacity(min(n, 4096))
                for i in 0..<min(n, 4096) {
                    let o = base + i * size
                    switch type {
                    case 1, 7: guard o < b.count else { break }; values.append(Double(b[o]))
                    case 6: guard o < b.count else { break }; values.append(Double(Int8(bitPattern: b[o])))
                    case 3: if let v = u16(o) { values.append(Double(v)) }
                    case 8: if let v = u16(o) { values.append(Double(Int16(truncatingIfNeeded: v))) }
                    case 4: if let v = u32(o) { values.append(Double(v)) }
                    case 9: if let v = u32(o) { values.append(Double(Int32(truncatingIfNeeded: v))) }
                    case 5: if let p = u32(o), let q = u32(o + 4), q != 0 { values.append(Double(p) / Double(q)) }
                    case 10: if let p = u32(o), let q = u32(o + 4), q != 0 { values.append(Double(Int32(truncatingIfNeeded: p)) / Double(Int32(truncatingIfNeeded: q))) }
                    default: break
                    }
                }
                ifd.tags[tag] = values
            }
            result.append(ifd)
            if let sub = ifd.tags[330] { queue.append(contentsOf: sub.map { Int($0) }) }
            if let next = u32(offset + 2 + 12 * count), next > 0 { queue.append(next) }
        }
        return result
    }

    /// The bytes of an uncompressed IFD's strips, in order, or nil when they run past the file.
    static func stripData(_ b: UnsafeBufferPointer<UInt8>, _ ifd: IFD, expected: Int) -> [UInt8]? {
        var out: [UInt8] = []
        out.reserveCapacity(expected)
        for strip in ifd.strips {
            guard strip.offset >= 0, strip.count >= 0, strip.offset + strip.count <= b.count else { return nil }
            out.append(contentsOf: UnsafeBufferPointer(rebasing: b[strip.offset..<(strip.offset + strip.count)]))
            if out.count >= expected { break }
        }
        return out.count >= expected ? Array(out[0..<expected]) : nil
    }

    static func rgbPreview(_ b: UnsafeBufferPointer<UInt8>, _ ifd: IFD) -> RasterImage? {
        let w = ifd.width, h = ifd.height
        guard w > 0, h > 0, w * h <= 50_000_000, let rgb = stripData(b, ifd, expected: w * h * 3) else { return nil }
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for p in 0..<(w * h) { rgba[p * 4] = rgb[p * 3]; rgba[p * 4 + 1] = rgb[p * 3 + 1]; rgba[p * 4 + 2] = rgb[p * 3 + 2] }
        return RasterImage(width: w, height: h, rgba: rgba)
    }

    /// sRGB (D65) to XYZ, for turning the DNG's XYZ-to-camera matrix into camera-to-sRGB.
    static let srgbToXYZ: [Double] = [0.4124564, 0.3575761, 0.1804375, 0.2126729, 0.7151522, 0.0721750, 0.0193339, 0.1191920, 0.9503041]

    static func multiply(_ a: [Double], _ b: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: 9)
        for row in 0..<3 {
            for col in 0..<3 {
                var sum = 0.0
                for k in 0..<3 { sum += a[row * 3 + k] * b[k * 3 + col] }
                out[row * 3 + col] = sum
            }
        }
        return out
    }

    static func inverse(_ m: [Double]) -> [Double]? {
        func minor(_ a: Int, _ b: Int, _ c: Int, _ d: Int) -> Double { m[a] * m[b] - m[c] * m[d] }
        let c00 = minor(4, 8, 5, 7), c01 = minor(2, 7, 1, 8), c02 = minor(1, 5, 2, 4)
        let c10 = minor(5, 6, 3, 8), c11 = minor(0, 8, 2, 6), c12 = minor(2, 3, 0, 5)
        let c20 = minor(3, 7, 4, 6), c21 = minor(1, 6, 0, 7), c22 = minor(0, 4, 1, 3)
        let det: Double = m[0] * c00 + m[1] * c10 + m[2] * c20
        guard abs(det) > 1e-12 else { return nil }
        let c: [Double] = [c00, c01, c02, c10, c11, c12, c20, c21, c22]
        return c.map { $0 / det }
    }

    /// Camera RGB to sRGB: rows of (XYZ-to-camera x sRGB-to-XYZ) scaled to sum to 1, inverted,
    /// so that white stays white after white balance. Identity without a usable matrix.
    static func cameraToSRGB(_ colorMatrix: [Double]?) -> [Double] {
        let identity: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        guard let colorMatrix, colorMatrix.count >= 9 else { return identity }
        var camRGB = multiply(Array(colorMatrix[0..<9]), srgbToXYZ)
        for row in 0..<3 {
            let sum = camRGB[row * 3] + camRGB[row * 3 + 1] + camRGB[row * 3 + 2]
            guard abs(sum) > 1e-9 else { return identity }
            for col in 0..<3 { camRGB[row * 3 + col] /= sum }
        }
        return inverse(camRGB) ?? identity
    }

    static func srgbByte(_ linear: Double) -> UInt8 {
        let v = max(0, min(1, linear))
        let s = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        return UInt8((s * 255).rounded())
    }

    /// Half-size render of uncompressed 2 x 2 Bayer data.
    static func renderCFA(_ b: UnsafeBufferPointer<UInt8>, _ ifd: IFD, little: Bool, colorMatrix: [Double]?, neutral: [Double]?) -> RasterImage? {
        let w = ifd.width, h = ifd.height, bytesPer = ifd.bitsPerSample / 8
        guard w >= 2, h >= 2, w * h <= 100_000_000, ifd.tags[33421].map({ $0.count == 2 && $0[0] == 2 && $0[1] == 2 }) ?? true,
              let pattern = ifd.tags[33422].map({ $0.map(Int.init) }), pattern.count == 4, Set(pattern).isSubset(of: [0, 1, 2]),
              let raw = stripData(b, ifd, expected: w * h * bytesPer) else { return nil }
        let blacks = ifd.tags[50714] ?? [0]
        let black = blacks.isEmpty ? 0 : blacks.reduce(0, +) / Double(blacks.count)
        let white = ifd.tags[50717]?.first ?? Double((1 << ifd.bitsPerSample) - 1)
        guard white > black else { return nil }
        // Active area: top, left, bottom, right.
        let area = ifd.tags[50829].map { $0.map(Int.init) } ?? [0, 0, h, w]
        guard area.count == 4, area[0] >= 0, area[1] >= 0, area[2] <= h, area[3] <= w, area[2] - area[0] >= 2, area[3] - area[1] >= 2 else { return nil }
        var gains = [1.0, 1.0, 1.0]
        if let neutral, neutral.count >= 3, neutral.allSatisfy({ $0 > 0 }) { gains = neutral[0..<3].map { neutral[1] / $0 } }
        let matrix = cameraToSRGB(colorMatrix)
        let outW = (area[3] - area[1]) / 2, outH = (area[2] - area[0]) / 2
        func sample(_ x: Int, _ y: Int) -> Double {
            let o = (y * w + x) * bytesPer
            let v = bytesPer == 2 ? (little ? Int(raw[o]) | Int(raw[o + 1]) << 8 : Int(raw[o]) << 8 | Int(raw[o + 1])) : Int(raw[o])
            return max(0, (Double(v) - black) / (white - black))
        }
        var rgba = [UInt8](repeating: 255, count: outW * outH * 4)
        for oy in 0..<outH {
            for ox in 0..<outW {
                var sum = [0.0, 0.0, 0.0], n = [0.0, 0.0, 0.0]
                for dy in 0..<2 {
                    for dx in 0..<2 {
                        let colour = pattern[dy * 2 + dx]
                        sum[colour] += sample(area[1] + ox * 2 + dx, area[0] + oy * 2 + dy); n[colour] += 1
                    }
                }
                let cam = (0..<3).map { n[$0] > 0 ? min(1, sum[$0] / n[$0] * gains[$0]) : 0 }
                let p = (oy * outW + ox) * 4
                for row in 0..<3 {
                    rgba[p + row] = srgbByte(matrix[row * 3] * cam[0] + matrix[row * 3 + 1] * cam[1] + matrix[row * 3 + 2] * cam[2])
                }
            }
        }
        return RasterImage(width: outW, height: outH, rgba: rgba)
    }

    /// A picture from a DNG's uncompressed data: the CFA render when it reaches `maxPixelSize`
    /// (or no size is asked for) and the RGB preview does not, else the larger RGB preview.
    static func render(_ bytes: Data, maxPixelSize: Int?) -> RasterImage? {
        bytes.withUnsafeBytes { raw -> RasterImage? in
            let b = raw.bindMemory(to: UInt8.self)
            let all = ifds(b)
            guard !all.isEmpty else { return nil }
            let little = b[0] == 0x49
            let root = all[0]
            let preview = all.filter(\.isRGBPreview).max { $0.width * $0.height < $1.width * $1.height }
            let cfa = all.first(where: \.isCFA)
            let previewSide = preview.map { max($0.width, $0.height) } ?? 0
            let cfaSide = cfa.map { max($0.width, $0.height) / 2 } ?? 0
            let wanted = maxPixelSize ?? .max
            if let cfa, previewSide < min(wanted, cfaSide) {
                let neutral = cfa.tags[50728] ?? root.tags[50728]
                let matrix = cfa.tags[50721] ?? root.tags[50721]
                if let image = renderCFA(b, cfa, little: little, colorMatrix: matrix, neutral: neutral) { return image }
            }
            return preview.flatMap { rgbPreview(b, $0) }
        }
    }
}
