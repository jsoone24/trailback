import Foundation

/// Reads, without decoding pixels, the image facts the core takes from ImageIO, in ImageIO's own shape:
/// a dictionary with `PixelWidth`, `PixelHeight`, `Orientation` and the `{TIFF}`, `{Exif}` and `{GPS}`
/// dictionaries, holding the same keys and value types (`String`, `NSNumber`) ImageIO gives for them.
/// Used where ImageIO is missing (Windows, Linux); on a Mac it runs only in tests, against ImageIO.
///
/// Containers: JPEG (APP1 Exif, SOF size), PNG (IHDR, eXIf), HEIF/HEIC (primary item's `ispe` and its
/// Exif item), TIFF and the TIFF-based camera RAW files (DNG, NEF, ARW, CR2, ORF, RW2, PEF, …), Canon
/// CR3 (CMT boxes) and Fujifilm RAF (its embedded JPEG). Only the tags the core reads are kept.
enum ImageMetadataReader {
    /// The type identifier ImageIO would give the bytes (`public.jpeg`, `public.heic`, …), or nil.
    static func typeIdentifier(_ bytes: Data) -> String? { Container.sniff(bytes)?.typeIdentifier }

    /// The ImageIO-shaped properties of the first image, or nil when the bytes are not an image this reads.
    static func properties(_ bytes: Data) -> [String: Any]? {
        guard let container = Container.sniff(bytes) else { return nil }
        var facts = Facts()
        switch container {
        case .jpeg: readJPEG(bytes, into: &facts)
        case .png: readPNG(bytes, into: &facts)
        case .heic, .heif: readHEIF(bytes, into: &facts)
        case .tiff, .tiffRaw: readTIFF(bytes, at: 0, into: &facts, imageSize: true)
        case .cr3: readCR3(bytes, into: &facts)
        case .raf: readRAF(bytes, into: &facts)
        }
        return facts.dictionary
    }

    // MARK: Containers

    enum Container {
        case jpeg, png, heic, heif, tiff, tiffRaw(String), cr3, raf

        var typeIdentifier: String {
            switch self {
            case .jpeg: "public.jpeg"
            case .png: "public.png"
            case .heic: "public.heic"
            case .heif: "public.heif"
            case .tiff: "public.tiff"
            case .tiffRaw(let identifier): identifier
            case .cr3: "com.canon.cr3-raw-image"
            case .raf: "com.fuji.raw-image"
            }
        }

        static func sniff(_ bytes: Data) -> Container? {
            let b = [UInt8](bytes.prefix(32))
            guard b.count >= 12 else { return nil }
            if b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return .jpeg }
            if b.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
            if b.starts(with: Array("FUJIFILMCCD-RAW".utf8)) { return .raf }
            if b[4] == 0x66, b[5] == 0x74, b[6] == 0x79, b[7] == 0x70 { // ftyp
                let brand = String(decoding: b[8..<12], as: UTF8.self)
                if brand == "crx " { return .cr3 }
                if ["heic", "heix", "heim", "heis", "hevc", "hevx"].contains(brand) { return .heic }
                if ["mif1", "msf1", "heif"].contains(brand) {
                    // A plain HEIF brand: HEIC when a compatible brand says HEVC images.
                    let header = [UInt8](bytes.prefix(64))
                    let size = header.count >= 4 ? Int(header[0]) << 24 | Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3]) : 0
                    let compatible = stride(from: 16, to: min(size, header.count) - 3, by: 4).map { String(decoding: header[$0..<$0 + 4], as: UTF8.self) }
                    return compatible.contains { ["heic", "heix"].contains($0) } ? .heic : .heif
                }
                return nil
            }
            let little = b[0] == 0x49 && b[1] == 0x49, big = b[0] == 0x4D && b[1] == 0x4D
            guard little || big else { return nil }
            if little, b[2] == 0x52, b[3] == 0x4F || b[3] == 0x53 { return .tiffRaw("com.olympus.raw-image") } // ORF
            if little, b[2] == 0x55, b[3] == 0x00 { return .tiffRaw("com.panasonic.rw2-raw-image") }          // RW2
            let magic = little ? Int(b[2]) | Int(b[3]) << 8 : Int(b[2]) << 8 | Int(b[3])
            guard magic == 42 else { return nil }
            // Canon CR2 marks itself at byte 8; other TIFF-based RAW files are told apart by their make.
            if b[8] == 0x43, b[9] == 0x52 { return .tiffRaw("com.canon.cr2-raw-image") }
            var facts = Facts()
            readTIFF(bytes, at: 0, into: &facts, imageSize: false)
            if facts.isDNG { return .tiffRaw("com.adobe.raw-image") }
            if let make = facts.tiff["Make"] as? String, let raw = rawIdentifier(make: make) { return .tiffRaw(raw) }
            return .tiff
        }

        static func rawIdentifier(make: String) -> String? {
            let make = make.uppercased()
            if make.hasPrefix("NIKON") { return "com.nikon.raw-image" }
            if make.hasPrefix("SONY") { return "com.sony.raw-image" }
            if make.hasPrefix("PENTAX") || make.hasPrefix("RICOH") { return "com.pentax.raw-image" }
            if make.hasPrefix("SAMSUNG") { return "com.samsung.raw-image" }
            if make.hasPrefix("CANON") { return "com.canon.raw-image" }
            if make.hasPrefix("HASSELBLAD") { return "com.hasselblad.raw-image" }
            if make.hasPrefix("LEAF") || make.hasPrefix("PHASE ONE") { return "com.phaseone.raw-image" }
            if make.hasPrefix("KODAK") { return "com.kodak.raw-image" }
            if make.hasPrefix("EPSON") { return "com.epson.raw-image" }
            if make.hasPrefix("MINOLTA") || make.hasPrefix("KONICA") { return "com.konicaminolta.raw-image" }
            if make.hasPrefix("LEICA") { return "com.leica.raw-image" }
            if make.hasPrefix("SIGMA") { return "com.sigma.raw-image" }
            return nil
        }
    }

    // MARK: Gathered facts

    struct Facts {
        var width: Int?, height: Int?, orientation: Int?
        var tiff: [String: Any] = [:], exif: [String: Any] = [:], gps: [String: Any] = [:]
        var isDNG = false
        /// Image sizes found in a TIFF structure (IFD0 and its sub-IFDs), for RAW files.
        var tiffSizes: [(width: Int, height: Int)] = []

        var dictionary: [String: Any] {
            var out: [String: Any] = [:]
            if let width { out["PixelWidth"] = NSNumber(value: width) }
            if let height { out["PixelHeight"] = NSNumber(value: height) }
            if let orientation { out["Orientation"] = NSNumber(value: orientation) }
            if !tiff.isEmpty { out["{TIFF}"] = tiff }
            if !exif.isEmpty { out["{Exif}"] = exif }
            if !gps.isEmpty { out["{GPS}"] = gps }
            return out
        }
    }

    // MARK: JPEG

    static func readJPEG(_ bytes: Data, into facts: inout Facts) {
        let b = bytes
        var at = b.startIndex + 2
        var sawExif = false
        while at + 4 <= b.endIndex {
            guard b[at] == 0xFF else { return }
            let marker = b[at + 1]
            if marker == 0xFF { at += 1; continue }
            if marker == 0xD8 || (0xD0...0xD7).contains(marker) || marker == 0x01 { at += 2; continue }
            if marker == 0xD9 || marker == 0xDA { return } // end, or the scan: no header facts after it
            let length = Int(b[at + 2]) << 8 | Int(b[at + 3])
            guard length >= 2, at + 2 + length <= b.endIndex else { return }
            let body = at + 4, end = at + 2 + length
            if marker == 0xE1, !sawExif, end - body >= 6, b[body..<body + 6].elementsEqual(Array("Exif\0\0".utf8)) {
                sawExif = true
                readTIFF(b.subdata(in: (body + 6)..<end), at: 0, into: &facts, imageSize: false)
            } else if [0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF].contains(marker), end - body >= 5, facts.width == nil {
                facts.height = Int(b[body + 1]) << 8 | Int(b[body + 2])
                facts.width = Int(b[body + 3]) << 8 | Int(b[body + 4])
            }
            at = end
        }
    }

    // MARK: PNG

    static func readPNG(_ bytes: Data, into facts: inout Facts) {
        var at = bytes.startIndex + 8
        while at + 12 <= bytes.endIndex {
            let length = Int(TIFFReader.u32(bytes, at, little: false))
            let type = String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self)
            let body = at + 8
            guard length >= 0, body + length + 4 <= bytes.endIndex else { return }
            if type == "IHDR", length >= 8 {
                facts.width = Int(TIFFReader.u32(bytes, body, little: false))
                facts.height = Int(TIFFReader.u32(bytes, body + 4, little: false))
            } else if type == "eXIf" {
                readTIFF(bytes.subdata(in: body..<(body + length)), at: 0, into: &facts, imageSize: false)
            } else if type == "IDAT" || type == "IEND" {
                // eXIf must come before the image data to count, as ImageIO reads it.
                return
            }
            at = body + length + 4
        }
    }

    // MARK: HEIF

    struct Box { let type: String; let body: Range<Int> }

    static func boxes(_ bytes: Data, in range: Range<Int>) -> [Box] {
        var out: [Box] = [], at = range.lowerBound
        while at + 8 <= range.upperBound {
            var size = Int(TIFFReader.u32(bytes, at, little: false))
            let type = String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self)
            var header = 8
            if size == 1 {
                guard at + 16 <= range.upperBound else { break }
                size = Int(clamping: TIFFReader.u64(bytes, at + 8))
                header = 16
            } else if size == 0 {
                size = range.upperBound - at
            }
            guard size >= header, at + size <= range.upperBound else { break }
            out.append(Box(type: type, body: (at + header)..<(at + size)))
            at += size
        }
        return out
    }

    static func readHEIF(_ bytes: Data, into facts: inout Facts) {
        let whole = bytes.startIndex..<bytes.endIndex
        guard let meta = boxes(bytes, in: whole).first(where: { $0.type == "meta" }), meta.body.count > 4 else { return }
        let children = boxes(bytes, in: (meta.body.lowerBound + 4)..<meta.body.upperBound) // full box: skip version/flags
        var primary: Int?
        var exifItems: [Int] = []
        var locations: [Int: [(offset: Int, length: Int, method: Int)]] = [:]
        var idat: Range<Int>?
        var properties: [Box] = []
        var associations: [Int: [Int]] = [:]
        for box in children {
            let b = box.body
            switch box.type {
            case "pitm":
                guard b.count >= 6 else { continue }
                primary = bytes[b.lowerBound] == 0 ? Int(TIFFReader.u16(bytes, b.lowerBound + 4, little: false)) : Int(TIFFReader.u32(bytes, b.lowerBound + 4, little: false))
            case "iinf":
                guard b.count >= 6 else { continue }
                let version = bytes[b.lowerBound]
                let first = b.lowerBound + 4 + (version == 0 ? 2 : 4)
                for entry in boxes(bytes, in: first..<b.upperBound) where entry.type == "infe" {
                    let e = entry.body
                    guard e.count >= 12, bytes[e.lowerBound] >= 2 else { continue }
                    let wide = bytes[e.lowerBound] >= 3
                    let id = wide ? Int(TIFFReader.u32(bytes, e.lowerBound + 4, little: false)) : Int(TIFFReader.u16(bytes, e.lowerBound + 4, little: false))
                    let typeAt = e.lowerBound + 4 + (wide ? 4 : 2) + 2
                    guard typeAt + 4 <= e.upperBound else { continue }
                    if String(decoding: bytes[typeAt..<(typeAt + 4)], as: UTF8.self) == "Exif" { exifItems.append(id) }
                }
            case "iloc":
                locations = readILOC(bytes, b)
            case "idat":
                idat = b
            case "iprp":
                for part in boxes(bytes, in: b) {
                    if part.type == "ipco" { properties = boxes(bytes, in: part.body) }
                    if part.type == "ipma" { associations.merge(readIPMA(bytes, part.body)) { $1 } }
                }
            default: continue
            }
        }
        if let primary, let indices = associations[primary] {
            for index in indices where index >= 1 && index <= properties.count {
                let property = properties[index - 1]
                if property.type == "ispe", property.body.count >= 12 {
                    facts.width = Int(TIFFReader.u32(bytes, property.body.lowerBound + 4, little: false))
                    facts.height = Int(TIFFReader.u32(bytes, property.body.lowerBound + 8, little: false))
                }
            }
        }
        for id in exifItems {
            guard let extents = locations[id], !extents.isEmpty else { continue }
            var payload = Data()
            for extent in extents {
                let base: Int
                if extent.method == 1 { guard let idat else { break }; base = idat.lowerBound } else if extent.method == 0 { base = bytes.startIndex } else { break }
                let start = base + extent.offset, end = start + extent.length
                guard extent.offset >= 0, extent.length >= 0, end <= bytes.endIndex else { break }
                payload.append(bytes.subdata(in: start..<end))
            }
            // The Exif item starts with the offset of the TIFF header after these four bytes.
            guard payload.count > 8 else { continue }
            let skip = Int(TIFFReader.u32(payload, payload.startIndex, little: false))
            let tiffAt = 4 + skip
            guard skip >= 0, tiffAt < payload.count else { continue }
            readTIFF(payload.subdata(in: (payload.startIndex + tiffAt)..<payload.endIndex), at: 0, into: &facts, imageSize: false)
            break
        }
    }

    static func readILOC(_ bytes: Data, _ b: Range<Int>) -> [Int: [(offset: Int, length: Int, method: Int)]] {
        guard b.count >= 8 else { return [:] }
        let version = Int(bytes[b.lowerBound])
        var at = b.lowerBound + 4
        let sizes = bytes[at], more = bytes[at + 1]
        let offsetSize = Int(sizes >> 4), lengthSize = Int(sizes & 0x0F), baseSize = Int(more >> 4)
        let indexSize = version == 1 || version == 2 ? Int(more & 0x0F) : 0
        at += 2
        func read(_ width: Int) -> Int? {
            guard at + width <= b.upperBound else { return nil }
            defer { at += width }
            switch width {
            case 0: return 0
            case 2: return Int(TIFFReader.u16(bytes, at, little: false))
            case 4: return Int(TIFFReader.u32(bytes, at, little: false))
            case 8: return Int(clamping: TIFFReader.u64(bytes, at))
            default: return nil
            }
        }
        guard let count = read(version < 2 ? 2 : 4) else { return [:] }
        var out: [Int: [(offset: Int, length: Int, method: Int)]] = [:]
        for _ in 0..<count {
            guard let id = read(version < 2 ? 2 : 4) else { break }
            var method = 0
            if version == 1 || version == 2 { guard let value = read(2) else { break }; method = value & 0x0F }
            guard read(2) != nil, let base = read(baseSize), let extents = read(2) else { break } // data reference index
            var list: [(offset: Int, length: Int, method: Int)] = []
            for _ in 0..<extents {
                if indexSize > 0 { guard read(indexSize) != nil else { return out } }
                guard let offset = read(offsetSize), let length = read(lengthSize) else { return out }
                list.append((base + offset, length, method))
            }
            out[id] = list
        }
        return out
    }

    static func readIPMA(_ bytes: Data, _ b: Range<Int>) -> [Int: [Int]] {
        guard b.count >= 8 else { return [:] }
        let version = bytes[b.lowerBound], flags = bytes[b.lowerBound + 3]
        var at = b.lowerBound + 4
        let count = Int(TIFFReader.u32(bytes, at, little: false)); at += 4
        var out: [Int: [Int]] = [:]
        for _ in 0..<count {
            let idWidth = version < 1 ? 2 : 4
            guard at + idWidth + 1 <= b.upperBound else { break }
            let id = idWidth == 2 ? Int(TIFFReader.u16(bytes, at, little: false)) : Int(TIFFReader.u32(bytes, at, little: false))
            at += idWidth
            let n = Int(bytes[at]); at += 1
            var indices: [Int] = []
            for _ in 0..<n {
                if flags & 1 == 1 {
                    guard at + 2 <= b.upperBound else { return out }
                    indices.append(Int(TIFFReader.u16(bytes, at, little: false) & 0x7FFF)); at += 2
                } else {
                    guard at + 1 <= b.upperBound else { return out }
                    indices.append(Int(bytes[at] & 0x7F)); at += 1
                }
            }
            out[id] = indices
        }
        return out
    }

    // MARK: Canon CR3, Fujifilm RAF

    static func readCR3(_ bytes: Data, into facts: inout Facts) {
        // moov / uuid(85c0b687-820f-11e0-8111-f4ce462b6a48) holds CMT1 (IFD0), CMT2 (Exif), CMT4 (GPS),
        // each a whole TIFF structure.
        let top = boxes(bytes, in: bytes.startIndex..<bytes.endIndex)
        guard let moov = top.first(where: { $0.type == "moov" }) else { return }
        for box in boxes(bytes, in: moov.body) where box.type == "uuid" && box.body.count > 16 {
            for part in boxes(bytes, in: (box.body.lowerBound + 16)..<box.body.upperBound) {
                let tiff = bytes.subdata(in: part.body)
                switch part.type {
                case "CMT1": readTIFF(tiff, at: 0, into: &facts, imageSize: false)
                case "CMT2": var exif = Facts(); TIFFReader(tiff)?.readIFD(at: TIFFReader(tiff)?.firstIFD ?? 0, as: .exif, into: &exif); facts.exif.merge(exif.exif) { $1 }
                case "CMT4": var gps = Facts(); TIFFReader(tiff)?.readIFD(at: TIFFReader(tiff)?.firstIFD ?? 0, as: .gps, into: &gps); facts.gps.merge(gps.gps) { $1 }
                default: continue
                }
            }
        }
        if let width = facts.exif["PixelXDimension"] as? NSNumber, let height = facts.exif["PixelYDimension"] as? NSNumber {
            facts.width = width.intValue; facts.height = height.intValue
        }
    }

    static func readRAF(_ bytes: Data, into facts: inout Facts) {
        guard bytes.count > 92 else { return }
        let offset = Int(TIFFReader.u32(bytes, bytes.startIndex + 84, little: false))
        let length = Int(TIFFReader.u32(bytes, bytes.startIndex + 88, little: false))
        guard offset > 0, length > 0, offset + length <= bytes.count else { return }
        readJPEG(bytes.subdata(in: (bytes.startIndex + offset)..<(bytes.startIndex + offset + length)), into: &facts)
        // The embedded JPEG is a preview; the photo's size is what its Exif says.
        if let width = facts.exif["PixelXDimension"] as? NSNumber, let height = facts.exif["PixelYDimension"] as? NSNumber {
            facts.width = width.intValue; facts.height = height.intValue
        }
    }

    // MARK: TIFF

    static func readTIFF(_ bytes: Data, at offset: Int, into facts: inout Facts, imageSize: Bool) {
        guard let reader = TIFFReader(bytes) else { return }
        reader.readIFD(at: reader.firstIFD, as: .primary, into: &facts)
        if imageSize {
            // The largest image a TIFF or RAW file holds (DNG and most RAW files keep a small preview in IFD0).
            if let largest = facts.tiffSizes.max(by: { $0.width * $0.height < $1.width * $1.height }) {
                facts.width = largest.width; facts.height = largest.height
            }
        }
    }
}

/// A TIFF structure: header, IFDs, and the few tags the core reads.
struct TIFFReader {
    let bytes: Data
    let little: Bool
    let firstIFD: Int

    enum IFDKind { case primary, exif, gps, sub }

    init?(_ bytes: Data) {
        guard bytes.count >= 8 else { return nil }
        let s = bytes.startIndex
        if bytes[s] == 0x49, bytes[s + 1] == 0x49 { little = true } else if bytes[s] == 0x4D, bytes[s + 1] == 0x4D { little = false } else { return nil }
        self.bytes = bytes
        firstIFD = Int(Self.u32(bytes, s + 4, little: little))
    }

    static func u16(_ d: Data, _ i: Int, little: Bool) -> UInt16 {
        guard i >= d.startIndex, i + 2 <= d.endIndex else { return 0 }
        return little ? UInt16(d[i]) | UInt16(d[i + 1]) << 8 : UInt16(d[i]) << 8 | UInt16(d[i + 1])
    }
    static func u32(_ d: Data, _ i: Int, little: Bool) -> UInt32 {
        guard i >= d.startIndex, i + 4 <= d.endIndex else { return 0 }
        return little ? UInt32(d[i]) | UInt32(d[i + 1]) << 8 | UInt32(d[i + 2]) << 16 | UInt32(d[i + 3]) << 24
            : UInt32(d[i]) << 24 | UInt32(d[i + 1]) << 16 | UInt32(d[i + 2]) << 8 | UInt32(d[i + 3])
    }
    static func u64(_ d: Data, _ i: Int) -> UInt64 { UInt64(u32(d, i, little: false)) << 32 | UInt64(u32(d, i + 4, little: false)) }

    struct Entry { let tag: Int; let type: Int; let count: Int; let valueAt: Int }

    /// Where the value of an entry starts: inline in the entry when it fits in four bytes.
    func entries(at offset: Int) -> [Entry] {
        let s = bytes.startIndex
        guard offset >= 8, s + offset + 2 <= bytes.endIndex else { return [] }
        let count = Int(Self.u16(bytes, s + offset, little: little))
        guard count > 0, s + offset + 2 + count * 12 <= bytes.endIndex else { return [] }
        return (0..<count).compactMap { index in
            let at = s + offset + 2 + index * 12
            let tag = Int(Self.u16(bytes, at, little: little)), type = Int(Self.u16(bytes, at + 2, little: little))
            let n = Int(Self.u32(bytes, at + 4, little: little))
            guard let unit = Self.unitSize(type), n >= 0, n <= 1 << 24 else { return nil }
            let total = unit * n
            let valueAt = total <= 4 ? at + 8 : s + Int(Self.u32(bytes, at + 8, little: little))
            guard valueAt >= s, valueAt + total <= bytes.endIndex else { return nil }
            return Entry(tag: tag, type: type, count: n, valueAt: valueAt)
        }
    }

    static func unitSize(_ type: Int) -> Int? {
        switch type {
        case 1, 2, 6, 7: 1
        case 3, 8: 2
        case 4, 9, 11, 13: 4
        case 5, 10, 12: 8
        default: nil
        }
    }

    func text(_ e: Entry) -> String? {
        guard e.type == 2 || e.type == 7 || e.type == 1 else { return nil }
        var raw = [UInt8](bytes[e.valueAt..<(e.valueAt + e.count)])
        if let end = raw.firstIndex(of: 0) { raw = Array(raw[..<end]) }
        return String(bytes: raw, encoding: .utf8) ?? String(bytes: raw, encoding: .isoLatin1)
    }

    func integer(_ e: Entry, _ index: Int = 0) -> Int? {
        guard index < e.count else { return nil }
        switch e.type {
        case 1, 7: return Int(bytes[e.valueAt + index])
        case 6: return Int(Int8(bitPattern: bytes[e.valueAt + index]))
        case 3: return Int(Self.u16(bytes, e.valueAt + index * 2, little: little))
        case 8: return Int(Int16(bitPattern: Self.u16(bytes, e.valueAt + index * 2, little: little)))
        case 4, 13: return Int(Self.u32(bytes, e.valueAt + index * 4, little: little))
        case 9: return Int(Int32(bitPattern: Self.u32(bytes, e.valueAt + index * 4, little: little)))
        default: return nil
        }
    }

    func real(_ e: Entry, _ index: Int = 0) -> Double? {
        guard index < e.count else { return nil }
        switch e.type {
        case 5:
            let n = Self.u32(bytes, e.valueAt + index * 8, little: little), d = Self.u32(bytes, e.valueAt + index * 8 + 4, little: little)
            return d == 0 ? nil : Double(n) / Double(d)
        case 10:
            let n = Int32(bitPattern: Self.u32(bytes, e.valueAt + index * 8, little: little)), d = Int32(bitPattern: Self.u32(bytes, e.valueAt + index * 8 + 4, little: little))
            return d == 0 ? nil : Double(n) / Double(d)
        case 11: return Double(Float(bitPattern: Self.u32(bytes, e.valueAt + index * 4, little: little)))
        case 12:
            let high = UInt64(Self.u32(bytes, e.valueAt + index * 8 + (little ? 4 : 0), little: little))
            let low = UInt64(Self.u32(bytes, e.valueAt + index * 8 + (little ? 0 : 4), little: little))
            return Double(bitPattern: high << 32 | low)
        default: return integer(e, index).map(Double.init)
        }
    }

    func readIFD(at offset: Int, as kind: IFDKind, into facts: inout ImageMetadataReader.Facts, depth: Int = 0) {
        guard depth < 4 else { return }
        let list = entries(at: offset)
        var width: Int?, height: Int?, subfileType = 0
        for e in list {
            switch (kind, e.tag) {
            case (.primary, 0x010F): if let v = text(e) { facts.tiff["Make"] = v }
            case (.primary, 0x0110): if let v = text(e) { facts.tiff["Model"] = v }
            case (.primary, 0x0112):
                if let v = integer(e), (1...8).contains(v) { facts.tiff["Orientation"] = NSNumber(value: v); facts.orientation = v }
            case (.primary, 0x8769): if let v = integer(e) { readIFD(at: v, as: .exif, into: &facts, depth: depth + 1) }
            case (.primary, 0x8825): if let v = integer(e) { readIFD(at: v, as: .gps, into: &facts, depth: depth + 1) }
            case (.primary, 0xC612): facts.isDNG = true
            case (.primary, 0x014A), (.sub, 0x014A):
                for index in 0..<min(e.count, 16) { if let v = integer(e, index) { readIFD(at: v, as: .sub, into: &facts, depth: depth + 1) } }
            case (.primary, 0x0100), (.sub, 0x0100): width = integer(e)
            case (.primary, 0x0101), (.sub, 0x0101): height = integer(e)
            case (.primary, 0x00FE), (.sub, 0x00FE): subfileType = integer(e) ?? 0
            case (.exif, 0x9003): if let v = text(e) { facts.exif["DateTimeOriginal"] = v }
            case (.exif, 0x9011): if let v = text(e) { facts.exif["OffsetTimeOriginal"] = v }
            case (.exif, 0xA434): if let v = text(e) { facts.exif["LensModel"] = v }
            case (.exif, 0xA002): if let v = integer(e) { facts.exif["PixelXDimension"] = NSNumber(value: v) }
            case (.exif, 0xA003): if let v = integer(e) { facts.exif["PixelYDimension"] = NSNumber(value: v) }
            case (.gps, 0x0001): if let v = text(e) { facts.gps["LatitudeRef"] = v }
            case (.gps, 0x0003): if let v = text(e) { facts.gps["LongitudeRef"] = v }
            case (.gps, 0x0002): if let v = degrees(e) { facts.gps["Latitude"] = NSNumber(value: v) }
            case (.gps, 0x0004): if let v = degrees(e) { facts.gps["Longitude"] = NSNumber(value: v) }
            case (.gps, 0x0007): if let v = clock(e) { facts.gps["TimeStamp"] = v }
            case (.gps, 0x001D): if let v = text(e) { facts.gps["DateStamp"] = v }
            case (.gps, 0x001F): if let v = real(e) { facts.gps["HPositioningError"] = NSNumber(value: v) }
            default: continue
            }
        }
        if let width, let height, width > 0, height > 0, kind == .primary || subfileType & 1 == 0 {
            facts.tiffSizes.append((width, height))
        }
    }

    /// Degrees, minutes and seconds as one number of degrees, as ImageIO gives it:
    /// ImageIO keeps the minutes to six significant digits (printf "%g"), so 33'59.5"
    /// reads as 33.9917' and 0.035" as 0.000583333', then adds minutes / 60 to the
    /// whole degrees. Measured on macOS 27.
    func degrees(_ e: Entry) -> Double? {
        guard let d = real(e, 0) else { return nil }
        let m = real(e, 1) ?? 0, s = real(e, 2) ?? 0
        let whole = d.rounded(.down)
        let minutes = (d - whole) * 60 + m + s / 60
        guard minutes.isFinite, let rounded = Double(String(format: "%g", minutes)) else { return d + m / 60 + s / 3600 }
        return whole + rounded / 60
    }

    /// "HH:mm:ss" (with ".ff" when the seconds have a fraction), as ImageIO gives the GPS time.
    func clock(_ e: Entry) -> String? {
        guard e.count >= 3, let h = real(e, 0), let m = real(e, 1), let s = real(e, 2), h.isFinite, m.isFinite, s.isFinite else { return nil }
        let whole = Int(s.rounded(.down))
        let fraction = s - Double(whole)
        let base = String(format: "%02d:%02d:%02d", Int(h), Int(m), whole)
        return fraction > 0 ? base + String(format: ".%02d", Int((fraction * 100).rounded(.down))) : base
    }
}
