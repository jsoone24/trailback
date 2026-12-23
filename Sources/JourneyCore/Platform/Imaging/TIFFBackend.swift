import Foundation

#if !canImport(ImageIO) && canImport(CStbImage)
/// Decodes plain TIFF pictures where ImageIO is missing: 8-bit (or 16-bit, read by its high byte) grey, RGB, RGBA and palette
/// pictures stored in strips, uncompressed, PackBits, LZW or Deflate, with or without the horizontal predictor, or JPEG-compressed, in strips or in tiles. Old-style
/// JPEG (compression 6), planar pictures and 16-bit YCbCr are left to the picture's absence: the import then defers its preview with a note, as for any file it cannot draw.
public struct TIFFImageBackend: ImageDecodingBackend {
    public init() {}
    public func canDecode(typeIdentifier: String) -> Bool { typeIdentifier == "public.tiff" }

    public func decode(_ bytes: Data, typeIdentifier: String, maxPixelSize: Int?) -> RasterImage? {
        bytes.withUnsafeBytes { raw -> RasterImage? in
            let buffer = raw.bindMemory(to: UInt8.self)
            guard let ifd = RawDNG.ifds(buffer).first else { return nil }
            let width = ifd.width, height = ifd.height, samples = ifd.samplesPerPixel
            let bits = ifd.bitsPerSample, photometric = ifd.photometric, compression = ifd.compression
            let jpeg = compression == 7
            guard width > 0, height > 0, width * height <= 300_000_000, ifd.planar == 1, (1...4).contains(samples),
                  [0, 1, 2, 3, 6].contains(photometric), photometric != 2 || samples >= 3, photometric != 3 || (samples == 1 && bits == 8),
                  jpeg || ([1, 5, 8, 32946, 32773].contains(compression) && (bits == 8 || bits == 16) && photometric != 6) else { return nil }
            // The pieces the picture is cut into: strips across the whole width, or tiles.
            struct Piece { var offset: Int; var count: Int; var x: Int; var y: Int; var w: Int; var h: Int }
            var pieces: [Piece] = []
            if let tw = ifd.first(322), let th = ifd.first(323), tw > 0, th > 0, let offsets = ifd.tags[324], let counts = ifd.tags[325], offsets.count == counts.count {
                let across = (width + tw - 1) / tw
                for (i, (o, c)) in zip(offsets, counts).enumerated() { pieces.append(Piece(offset: Int(o), count: Int(c), x: (i % across) * tw, y: (i / across) * th, w: tw, h: th)) }
            } else {
                let rowsPerStrip = max(1, min(ifd.rowsPerStrip, height))
                var row = 0
                for strip in ifd.strips { pieces.append(Piece(offset: strip.offset, count: strip.count, x: 0, y: row, w: width, h: min(rowsPerStrip, height - row))); row += rowsPerStrip }
            }
            guard !pieces.isEmpty, pieces.count <= 1_000_000 else { return nil }
            let tables: [UInt8] = jpeg ? (ifd.tags[347] ?? []).map { UInt8(truncatingIfNeeded: Int($0)) } : []
            let bytesPerPixel = max(1, samples * bits / 8)
            let palette = ifd.tags[320] ?? []
            let extra = ifd.tags[338]?.first.map { Int($0) } ?? 0 // 1 or 2: the last sample is alpha
            let little = buffer[0] == 0x49
            var rgba = [UInt8](repeating: 255, count: width * height * 4)
            var covered = 0
            for piece in pieces {
                guard piece.x < width, piece.y < height, piece.offset >= 0, piece.count > 0, piece.offset + piece.count <= buffer.count else { return nil }
                let source = UnsafeBufferPointer(rebasing: buffer[piece.offset..<piece.offset + piece.count])
                let w = min(piece.w, width - piece.x), h = min(piece.h, height - piece.y)
                if jpeg {
                    // JPEGTables hold the shared tables; each piece is a stream that leaves them out: tables without their end, piece without its start.
                    var stream = [UInt8]()
                    if tables.count > 4, source.count > 2 { stream = Array(tables.dropLast(2)) + Array(source.dropFirst(2)) } else { stream = Array(source) }
                    guard let image = StbImageBackend().decode(Data(stream), typeIdentifier: "public.jpeg", maxPixelSize: nil), image.width >= w, image.height >= h else { return nil }
                    for r in 0..<h {
                        let from = r * image.width * 4, to = ((piece.y + r) * width + piece.x) * 4
                        rgba.replaceSubrange(to..<to + w * 4, with: image.rgba[from..<from + w * 4])
                    }
                    covered += w * h
                    continue
                }
                let rowBytes = piece.w * bytesPerPixel, expected = piece.h * rowBytes
                var data: [UInt8]
                switch compression {
                case 1: data = Array(source.prefix(expected))
                case 32773: data = Self.packBits(source, expected: expected)
                case 8, 32946: data = (try? GzipInflater.zlibStream(Data(source), limit: expected)).map { [UInt8]($0) } ?? []
                default: data = Self.lzw(source, expected: expected)
                }
                // A last strip may hold fewer rows than the others; a tile always holds its full size.
                guard data.count >= h * rowBytes else { return nil }
                if ifd.first(317) == 2 && bits == 8 {
                    for r in 0..<h {
                        let start = r * rowBytes
                        if rowBytes > samples { for i in (start + samples)..<(start + rowBytes) { data[i] = data[i] &+ data[i - samples] } }
                    }
                }
                for r in 0..<h {
                    for c in 0..<w {
                        func sample(_ k: Int) -> UInt8 {
                            let at = r * rowBytes + c * bytesPerPixel + k * bits / 8
                            return bits == 8 ? data[at] : (little ? data[at + 1] : data[at])
                        }
                        let out = ((piece.y + r) * width + piece.x + c) * 4
                        switch photometric {
                        case 2:
                            rgba[out] = sample(0); rgba[out + 1] = sample(1); rgba[out + 2] = sample(2)
                            if samples == 4, extra != 0 { rgba[out + 3] = sample(3) }
                        case 3:
                            let index = Int(sample(0)), count = palette.count / 3
                            guard count > 0 else { return nil }
                            func level(_ k: Int) -> UInt8 { index < count ? UInt8(min(255, Int(palette[k * count + index]) >> 8)) : 0 }
                            rgba[out] = level(0); rgba[out + 1] = level(1); rgba[out + 2] = level(2)
                        default:
                            var v = sample(0)
                            if photometric == 0 { v = 255 - v }
                            rgba[out] = v; rgba[out + 1] = v; rgba[out + 2] = v
                            if samples == 2, extra != 0 { rgba[out + 3] = sample(1) }
                        }
                    }
                }
                covered += w * h
            }
            guard covered >= width * height else { return nil }
            return RasterImage(width: width, height: height, rgba: rgba)
        }
    }

    static func packBits(_ source: UnsafeBufferPointer<UInt8>, expected: Int) -> [UInt8] {
        var out: [UInt8] = []; out.reserveCapacity(expected)
        var i = 0
        while i < source.count, out.count < expected {
            let n = Int(Int8(bitPattern: source[i])); i += 1
            if n >= 0 {
                let end = min(i + n + 1, source.count); out.append(contentsOf: source[i..<end]); i = end
            } else if n != -128, i < source.count {
                out.append(contentsOf: repeatElement(source[i], count: 1 - n)); i += 1
            }
        }
        return Array(out.prefix(expected))
    }

    /// TIFF's LZW: codes of 9 to 12 bits, most significant bit first, a width change one code early.
    static func lzw(_ source: UnsafeBufferPointer<UInt8>, expected: Int) -> [UInt8] {
        var out: [UInt8] = []; out.reserveCapacity(expected)
        var table: [[UInt8]] = []
        func reset() { table = (0..<256).map { [UInt8($0)] } + [[], []] }
        reset()
        var width = 9, previous: [UInt8]? = nil
        var buffer: UInt32 = 0, count = 0, position = 0
        while out.count < expected {
            while count < width, position < source.count { buffer = buffer << 8 | UInt32(source[position]); position += 1; count += 8 }
            guard count >= width else { break }
            let code = Int((buffer >> UInt32(count - width)) & ((1 << UInt32(width)) - 1)); count -= width
            if code == 257 { break }
            if code == 256 { reset(); width = 9; previous = nil; continue }
            var entry: [UInt8]
            if code < table.count, !(code >= 256 && table[code].isEmpty) { entry = table[code] }
            else if let previous, code == table.count { entry = previous + [previous[0]] }
            else { break }
            out.append(contentsOf: entry)
            if let previous { table.append(previous + [entry[0]]) }
            previous = entry
            if table.count >= 2047 { width = 12 } else if table.count >= 1023 { width = 11 } else if table.count >= 511 { width = 10 }
        }
        return Array(out.prefix(expected))
    }
}
#endif
