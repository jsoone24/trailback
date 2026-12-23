import Foundation
import Testing
#if canImport(zlib)
#if canImport(zlib)
import zlib
#endif
#endif
@testable import JourneyCore

/// The Windows/Linux stand-in for zlib in OSMFileContents.
struct GzipInflaterTests {
    /// 300 OSM nodes, gzip -9 (dynamic Huffman blocks), made with zlib.
    static let osm = Data(base64Encoded: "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")!
    static let osmText: Data = {
        var text = "<osm version=\"0.6\">"
        for index in 0..<300 {
            text += "<node id=\"\(index)\" lat=\"37.\(String(format: "%04d", index))\" lon=\"126.\(String(format: "%04d", index * 7 % 10000))\"/>"
        }
        return Data((text + "</osm>").utf8)
    }()

    /// A gzip member made of stored blocks, with every optional header field.
    static func storedMember(_ raw: [UInt8], blockSize: Int = 1000) -> Data {
        var header: [UInt8] = [0x1f, 0x8b, 8, 0x02 | 0x04 | 0x08 | 0x10, 0, 0, 0, 0, 0, 3]
        header += [3, 0, 0x61, 0x62, 0x63]
        header += Array("map.osm".utf8) + [0]
        header += Array("comment".utf8) + [0]
        let headerCRC = CRC32.checksum(header) & 0xFFFF
        var bytes = header
        bytes += [UInt8(headerCRC & 0xFF), UInt8(headerCRC >> 8)]
        var offset = 0
        repeat {
            let count = min(blockSize, raw.count - offset)
            let final: UInt8 = offset + count == raw.count ? 1 : 0
            bytes += [final, UInt8(count & 0xFF), UInt8(count >> 8), UInt8(~count & 0xFF), UInt8((~count >> 8) & 0xFF)]
            bytes += raw[offset..<(offset + count)]
            offset += count
        } while offset < raw.count
        let crc = CRC32.checksum(raw), size = UInt32(raw.count)
        for shift in stride(from: 0, to: 32, by: 8) { bytes.append(UInt8(crc >> UInt32(shift) & 0xFF)) }
        for shift in stride(from: 0, to: 32, by: 8) { bytes.append(UInt8(size >> UInt32(shift) & 0xFF)) }
        return Data(bytes)
    }

    @Test func readsAZlibMember() throws {
        #expect(try GzipInflater.member(Self.osm, limit: 1 << 26, peek: false) == Self.osmText)
        #expect(CRC32.checksum(Self.osmText) == 2_917_154_297)
    }

    @Test func readsStoredBlocksAndHeaderFields() throws {
        let raw = (0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        #expect(try GzipInflater.member(Self.storedMember(raw), limit: 1 << 26, peek: false) == Data(raw))
    }

    @Test func refusesWhatZlibRefuses() {
        let whole = Self.osm
        var badCRC = whole; badCRC[whole.count - 8] ^= 1
        var badSize = whole; badSize[whole.count - 1] ^= 1
        for bytes in [Data(whole.prefix(whole.count - 1)), whole + Data([0, 0]), badCRC, badSize, Data("plain".utf8)] {
            #expect(throws: GzipInflater.Failure.format) { try GzipInflater.member(bytes, limit: 1 << 26, peek: false) }
        }
        #expect(throws: GzipInflater.Failure.size) { try GzipInflater.member(whole, limit: 1000, peek: false) }
    }

    @Test func prefixReadStopsAtTheLimitOrTheEndOfACutFile() throws {
        #expect(try GzipInflater.member(Self.osm, limit: 100, peek: true) == Self.osmText.prefix(100))
        let cut = try GzipInflater.member(Self.osm.prefix(600), limit: 65_536, peek: true)
        #expect(!cut.isEmpty && Self.osmText.starts(with: cut))
    }

    #if canImport(zlib)
    /// On the Mac the app keeps zlib; the stand-in must give the same bytes for what zlib writes.
    @Test(arguments: [0, 1, 6, 9])
    func agreesWithZlib(level: Int32) throws {
        var generator = SystemRandomNumberGenerator()
        var raw = [UInt8]()
        let words = (0..<200).map { _ in Array("<node lat=\"37.5\" k=\"name\" v=\"".utf8.shuffled(using: &generator).prefix(Int.random(in: 1...12, using: &generator))) }
        while raw.count < 400_000 { raw += words.randomElement(using: &generator)! + [0x20] }
        var stream = z_stream()
        try #require(deflateInit2_(&stream, level, Z_DEFLATED, MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK)
        defer { deflateEnd(&stream) }
        var packed = [UInt8](repeating: 0, count: Int(deflateBound(&stream, uLong(raw.count))) + 64)
        let status = raw.withUnsafeMutableBufferPointer { input in
            packed.withUnsafeMutableBufferPointer { output in
                stream.next_in = input.baseAddress; stream.avail_in = uInt(input.count)
                stream.next_out = output.baseAddress; stream.avail_out = uInt(output.count)
                return deflate(&stream, Z_FINISH)
            }
        }
        try #require(status == Z_STREAM_END)
        let member = Data(packed.prefix(Int(stream.total_out)))
        #expect(try GzipInflater.member(member, limit: 1 << 26, peek: false) == Data(raw))
    }
    #endif
}
