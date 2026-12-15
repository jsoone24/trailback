import Compression
import Foundation

/// The packed form of a fetched road area in the road cache (`network_packed`): the raw bytes
/// compressed with LZFSE, beside their length and the digest of the raw bytes. Only the explicit
/// `packRoadCache` writes it; every reader accepts both forms, and a new fetch is always kept raw.
enum RoadAreaPacking {
    /// `codec` 1: Apple's LZFSE.
    static let lzfse = 1
    /// Larger than any area 동선 계산 fetches (the largest is tens of megabytes); a stored length
    /// beyond it is damage, never a size to allocate.
    static let largestRawSize = 1 << 31

    /// The packed bytes, or nil when packing would not make them smaller.
    static func pack(_ raw: Data) -> Data? {
        guard !raw.isEmpty, raw.count <= largestRawSize else { return nil }
        // The packed bytes must be smaller than the raw ones: a destination of one byte less refuses the rest.
        let capacity = raw.count - 1
        guard capacity > 0 else { return nil }
        var packed = Data(count: capacity)
        let written = packed.withUnsafeMutableBytes { target in
            raw.withUnsafeBytes { source in
                compression_encode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, capacity,
                    source.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_LZFSE)
            }
        }
        guard written > 0, written < raw.count else { return nil }
        packed.count = written
        return packed
    }

    /// The raw bytes of a packed row, or nil when the codec is unknown or the bytes do not unpack to
    /// exactly `rawSize` bytes. The caller still checks the digest the area was kept under.
    static func unpack(codec: Int, rawSize: Int, _ packed: Data) -> Data? {
        guard codec == lzfse, rawSize > 0, rawSize <= largestRawSize, !packed.isEmpty else { return nil }
        // One byte more than expected, so that a stream longer than `rawSize` is caught, not cut.
        let capacity = rawSize + 1
        var raw = Data(count: capacity)
        let written = raw.withUnsafeMutableBytes { target in
            packed.withUnsafeBytes { source in
                compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, capacity,
                    source.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_LZFSE)
            }
        }
        guard written == rawSize else { return nil }
        raw.count = rawSize
        return raw
    }
}
