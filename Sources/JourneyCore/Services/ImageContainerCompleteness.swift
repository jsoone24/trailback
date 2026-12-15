import Foundation

/// Declared byte extents only, not compressed-pixel, CRC, item-reference or all-frame validation.
enum ImageContainerCompleteness {
    enum ReadError: LocalizedError, Equatable {
        case incomplete(String), invalid(String)
        var shouldDefer: Bool { if case .invalid = self { return false }; return true }
        var errorDescription: String? {
            switch self {
            case .incomplete(let format): String(localized: "\(String(describing: format)) 파일을 끝까지 읽지 못해 추가를 보류했습니다. 내보내기가 끝난 뒤 다시 확인하세요.")
            case .invalid(let format): String(localized: "\(String(describing: format)) 파일 구조를 읽지 못했습니다. 원본 파일을 확인하세요.")
            }
        }
    }

    static func png(_ url: URL) throws {
        let reader = try ImageContainerReader(url, format: "PNG")
        guard try reader.read(at: 0, count: 8) == Data([137, 80, 78, 71, 13, 10, 26, 10]) else { throw ReadError.invalid("PNG") }
        var offset: UInt64 = 8, sawData = false
        for index in 0..<1_000_000 {
            try Task.checkCancellation()
            let header = try reader.read(at: offset, count: 8)
            let length = header.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            let kind = String(decoding: header.suffix(4), as: UTF8.self)
            guard length <= 0x7fff_ffff, index != 0 || (kind == "IHDR" && length == 13) else { throw ReadError.invalid("PNG") }
            // Include the four-byte CRC, without claiming to validate its value.
            try reader.requireRange(offset, length + 12)
            if kind == "IDAT" { sawData = true }
            if kind == "IEND" {
                guard length == 0, sawData else { throw ReadError.invalid("PNG") }
                return // Validate the primary PNG stream; do not interpret any application trailer.
            }
            offset += length + 12
        }
        throw ReadError.invalid("PNG")
    }

    static func heif(_ url: URL) throws {
        let reader = try ImageContainerReader(url, format: "HEIF")
        var offset: UInt64 = 0, sawType = false, boxes = 0
        while offset < reader.length {
            try Task.checkCancellation()
            boxes += 1
            guard boxes <= 1_000_000 else { throw ReadError.invalid("HEIF") }
            let header = try reader.read(at: offset, count: 8)
            var size = header.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            let kind = String(decoding: header.suffix(4), as: UTF8.self)
            var headerLength: UInt64 = 8
            if size == 1 {
                size = try reader.read(at: offset + 8, count: 8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                headerLength = 16
            } else if size == 0 { size = reader.length - offset }
            guard size >= headerLength else { throw ReadError.invalid("HEIF") }
            try reader.requireRange(offset, size)
            sawType = sawType || kind == "ftyp"
            offset += size
        }
        guard sawType else { throw ReadError.invalid("HEIF") }
    }

}

final class ImageContainerReader {
    private typealias ReadError = ImageContainerCompleteness.ReadError
    let length: UInt64
    private let handle: FileHandle
    private let format: String
    init(_ url: URL, format: String) throws {
        self.format = format
        handle = try FileHandle(forReadingFrom: url)
        do { length = try handle.seekToEnd() }
        catch { try? handle.close(); throw error }
    }
    deinit { try? handle.close() }
    func requireRange(_ offset: UInt64, _ count: UInt64) throws {
        guard offset <= length, count <= length - offset else { throw ReadError.incomplete(format) }
    }
    func read(at offset: UInt64, count: Int) throws -> Data {
        try Task.checkCancellation()
        guard (0...64).contains(count) else { throw ReadError.invalid(format) }
        try requireRange(offset, UInt64(count))
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw ReadError.incomplete(format) }
        return data
    }
    func integer(at offset: UInt64, count: Int, littleEndian: Bool = false) throws -> UInt64 {
        let data = try read(at: offset, count: count)
        if littleEndian { return data.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        return data.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }
}
