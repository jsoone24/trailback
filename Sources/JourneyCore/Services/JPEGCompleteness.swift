import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#endif

/// Structural completion only: ImageIO may decode a truncated JPEG without reporting an error.
/// Follows T.81 Annex B marker lengths/stuffing, without decoding or asserting entropy integrity.
enum JPEGCompleteness {
    enum ReadError: LocalizedError {
        case incomplete, invalid
        var errorDescription: String? {
            switch self {
            case .incomplete: String(localized: "JPEG 파일의 끝까지 읽지 못했습니다. 내보내기가 끝난 뒤 다시 확인하세요.")
            case .invalid: String(localized: "JPEG 파일 구조를 읽지 못했습니다. 원본 파일이 정상인지 확인하세요.")
            }
        }
    }

    static func check(_ url: URL) throws {
        let handle = try WindowsFileGuard.readingHandle(url)
        defer { try? handle.close() }
        try check(Reader(read: { try handle.read(upToCount: 64 * 1024) }))
    }

    /// The same check over bytes already read.
    static func check(_ data: Data) throws {
        var offset = 0
        try check(Reader(read: {
            guard offset < data.count else { return Data() }
            defer { offset = min(data.count, offset + 64 * 1024) }
            return data.subdata(in: offset..<min(data.count, offset + 64 * 1024))
        }))
    }

    private static func check(_ start: Reader) throws {
        var reader = start
        guard try reader.byte() == 0xff, try reader.byte() == 0xd8 else { throw ReadError.invalid }
        var inScan = false, sawScan = false
        while true {
            try Task.checkCancellation()
            if inScan { try reader.skipToMarker() }
            else if try reader.byte() != 0xff { throw ReadError.invalid }
            var marker = try reader.byte()
            while marker == 0xff { marker = try reader.byte() }
            if inScan && marker == 0 { continue } // Stuffed entropy byte, not a marker.
            if marker == 0xd9 {
                guard sawScan else { throw ReadError.invalid }
                return // Trailing application data is allowed; embedded thumbnails were skipped by length.
            }
            if marker == 0x01 { continue } // TEM stands alone.
            if (0xd0...0xd7).contains(marker) {
                guard inScan else { throw ReadError.invalid }
                continue
            }
            guard marker >= 0xc0, marker != 0xd8 else { throw ReadError.invalid }
            let length = try Int(reader.byte()) * 256 + Int(reader.byte())
            guard length >= 2 else { throw ReadError.invalid }
            try reader.skip(length - 2)
            if marker == 0xda { sawScan = true; inScan = true }
            else { inScan = inScan && marker == 0xdc } // DNL may occur within a scan.
        }
    }

    private struct Reader {
        let read: () throws -> Data?
        var buffer = Data()
        var offset = 0

        mutating func refill() throws {
            guard offset == buffer.count else { return }
            try Task.checkCancellation()
            buffer = try read() ?? Data()
            offset = 0
            guard !buffer.isEmpty else { throw ReadError.incomplete }
        }

        mutating func byte() throws -> UInt8 {
            try refill()
            defer { offset += 1 }
            return buffer[offset]
        }

        mutating func skip(_ count: Int) throws {
            var remaining = count
            while remaining > 0 {
                try refill()
                let consumed = min(remaining, buffer.count - offset)
                offset += consumed
                remaining -= consumed
            }
        }

        /// Search buffered entropy in native code rather than allocating the whole photo or bytewise I/O.
        mutating func skipToMarker() throws {
            while true {
                try refill()
                let found: Int? = buffer.withUnsafeBytes { bytes in
                    let start = bytes.baseAddress!.advanced(by: offset)
                    return memchr(start, 0xff, bytes.count - offset).map { start.distance(to: $0) }
                }
                if let found { offset += found + 1; return }
                offset = buffer.count
            }
        }
    }
}
