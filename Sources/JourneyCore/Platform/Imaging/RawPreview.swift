import Foundation

/// The JPEG previews a camera RAW file carries (DNG, CR2, CR3, NEF, ARW, RAF, ORF, RW2, ...).
/// Off the Mac nothing renders RAW sensor data, so thumbnails and AI copies use the largest
/// preview the camera wrote. It is stored the way the sensor is, so the RAW's EXIF orientation
/// still turns it upright, as ImageIO's rendering is turned.
enum RawPreview {
    struct Candidate: Equatable {
        let range: Range<Int>
        let width: Int
        let height: Int
    }

    static func isRaw(_ typeIdentifier: String) -> Bool {
        typeIdentifier.hasSuffix("raw-image")
    }

    /// The baseline or progressive JPEG in `bytes` with the most pixels, or nil.
    static func largestJPEG(_ bytes: Data) -> Data? {
        guard let best = candidates(bytes).max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        let start = bytes.startIndex
        return bytes.subdata(in: (start + best.range.lowerBound)..<(start + best.range.upperBound))
    }

    static func candidates(_ bytes: Data) -> [Candidate] {
        bytes.withUnsafeBytes { raw -> [Candidate] in
            let b = raw.bindMemory(to: UInt8.self)
            var found: [Candidate] = []
            var index = 0
            while index + 3 < b.count, found.count < 32 {
                if b[index] == 0xFF, b[index + 1] == 0xD8, b[index + 2] == 0xFF, let candidate = jpeg(b, at: index) {
                    found.append(candidate)
                    index = candidate.range.upperBound
                } else {
                    index += 1
                }
            }
            return found
        }
    }

    /// Walks one JPEG's segments from its SOI to its EOI.
    static func jpeg(_ b: UnsafeBufferPointer<UInt8>, at start: Int) -> Candidate? {
        var index = start + 2
        var size: (Int, Int)?
        func be16(_ at: Int) -> Int { Int(b[at]) << 8 | Int(b[at + 1]) }
        while index + 3 < b.count {
            guard b[index] == 0xFF else { return nil }
            let marker = b[index + 1]
            if marker == 0xFF { index += 1; continue }
            if marker == 0xD9 {
                guard let (width, height) = size else { return nil }
                return Candidate(range: start..<(index + 2), width: width, height: height)
            }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { index += 2; continue }
            let length = be16(index + 2)
            guard length >= 2, index + 2 + length <= b.count else { return nil }
            switch marker {
            case 0xC0, 0xC1, 0xC2:
                // 8-bit baseline, extended or progressive: what the decoders off the Mac read.
                guard length >= 8, b[index + 4] == 8 else { return nil }
                let height = be16(index + 5), width = be16(index + 7)
                guard width > 0, height > 0 else { return nil }
                size = (width, height)
            case 0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF:
                return nil // lossless or arithmetic: RAW sensor data, not a preview
            default: break
            }
            index += 2 + length
            if marker == 0xDA {
                // Entropy-coded data runs to the next marker that is not stuffing or a restart.
                while index + 1 < b.count {
                    if b[index] == 0xFF {
                        let next = b[index + 1]
                        if next == 0x00 || (0xD0...0xD7).contains(next) || next == 0xFF { index += next == 0xFF ? 1 : 2; continue }
                        break
                    }
                    index += 1
                }
            }
        }
        return nil
    }
}

#if !canImport(ImageIO) && canImport(CStbImage)
/// Decodes a RAW file's largest embedded JPEG preview.
struct RawPreviewBackend: ImageDecodingBackend {
    func canDecode(typeIdentifier: String) -> Bool { RawPreview.isRaw(typeIdentifier) }
    func decode(_ bytes: Data, typeIdentifier: String, maxPixelSize: Int?) -> RasterImage? {
        let jpeg = RawPreview.candidates(bytes).max(by: { $0.width * $0.height < $1.width * $1.height })
        let jpegSide = jpeg.map { max($0.width, $0.height) } ?? 0
        // A DNG without a JPEG big enough may still hold uncompressed previews or sensor data.
        if jpegSide < (maxPixelSize ?? 2048), typeIdentifier == "com.adobe.raw-image",
           let rendered = RawDNG.render(bytes, maxPixelSize: maxPixelSize), max(rendered.width, rendered.height) > jpegSide {
            return rendered
        }
        guard let preview = RawPreview.largestJPEG(bytes) else { return nil }
        return StbImageBackend().decode(preview, typeIdentifier: "public.jpeg", maxPixelSize: maxPixelSize)
    }
}
#endif
