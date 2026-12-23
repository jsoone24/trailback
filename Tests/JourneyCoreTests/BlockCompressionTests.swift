import Foundation
import Testing
#if canImport(Compression)
#if canImport(Compression)
import Compression
#endif
#endif
@testable import JourneyCore

/// The compression the core keeps on disk reads the same on every platform: Apple's LZ4 stream is read
/// and written by `AppleLZ4Stream` where the Compression framework is missing, and on a Mac that reader
/// must agree with the framework byte for byte. Synthetic bytes only.
struct BlockCompressionTests {
    /// Text-like bytes with repeats (as road and place blocks have), plus a stretch that does not compress.
    static func sample(_ count: Int, seed: UInt64 = 7) -> [UInt8] {
        var state = seed, out: [UInt8] = []
        out.reserveCapacity(count)
        let words = ["<way id='", "<nd ref='", "highway", "residential", "name:ko", "' lat='37.", "'/>"].map { Array($0.utf8) }
        while out.count < count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            if state >> 60 == 0 {
                for _ in 0..<32 { state = state &* 6_364_136_223_846_793_005 &+ 1; out.append(UInt8(truncatingIfNeeded: state >> 33)) }
            } else {
                out += words[Int(state >> 33) % words.count]
                out += Array(String(state % 10_000).utf8)
            }
        }
        return Array(out.prefix(count))
    }

    static func encode(_ raw: [UInt8], _ algorithm: BlockCompression.Algorithm) -> [UInt8]? {
        let capacity = raw.count + raw.count / 255 + 64
        var out = [UInt8](repeating: 0, count: capacity)
        let written = raw.withUnsafeBytes { source in out.withUnsafeMutableBytes { BlockCompression.encode(source, into: $0, algorithm) } }
        return written > 0 ? Array(out.prefix(written)) : nil
    }

    static func decode(_ packed: [UInt8], capacity: Int, _ algorithm: BlockCompression.Algorithm) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: capacity)
        let written = packed.withUnsafeBytes { source in out.withUnsafeMutableBytes { BlockCompression.decode(source, into: $0, algorithm) } }
        return Array(out.prefix(written))
    }

    @Test(arguments: [1, 5, 13, 200, 70_000, (1 << 20) + 4_321])
    func lz4RoundTrips(count: Int) throws {
        let raw = Self.sample(count)
        let packed = try #require(Self.encode(raw, .lz4))
        #expect(Self.decode(packed, capacity: raw.count, .lz4) == raw)
        // One byte more room than needed: the stream still ends where it should.
        #expect(Self.decode(packed, capacity: raw.count + 1, .lz4) == raw)
    }

    @Test func lz4OwnWriterRoundTripsAndShrinks() {
        let raw = Self.sample(300_000)
        var out = [UInt8](repeating: 0, count: raw.count + raw.count / 255 + 64)
        let written = raw.withUnsafeBytes { source in out.withUnsafeMutableBytes { AppleLZ4Stream.encode(source, into: $0) } }
        #expect(written > 0 && written < raw.count)
        var back = [UInt8](repeating: 0, count: raw.count)
        let read = out.prefix(written).withUnsafeBytes { source in back.withUnsafeMutableBytes { AppleLZ4Stream.decode(source, into: $0) } }
        #expect(read == raw.count && back == raw)
    }

    @Test func lz4StreamFraming() {
        // A stored block, then a compressed block whose match reaches back into the stored one
        // (one literal "d", then 4 bytes from 4 back: "abcd"), then the end.
        var stream: [UInt8] = Array("bv4-".utf8)
        stream += [3, 0, 0, 0] as [UInt8]
        stream += Array("abc".utf8)
        stream += Array("bv41".utf8)
        stream += [5, 0, 0, 0, 4, 0, 0, 0, 0x10, 0x64, 4, 0] as [UInt8]
        stream += Array("bv4$".utf8)
        #expect(Self.decode(stream, capacity: 8, .lz4) == Array("abcdabcd".utf8))
        var stored: [UInt8] = Array("bv4-".utf8)
        stored += [3, 0, 0, 0] as [UInt8]
        stored += Array("abc".utf8)
        stored += Array("bv4$".utf8)
        #expect(Self.decode(stored, capacity: 3, .lz4) == Array("abc".utf8))
        // Without the end mark the whole blocks still read, as the Compression framework reads them.
        #expect(Self.decode(Array(stored.dropLast(4)), capacity: 3, .lz4) == Array("abc".utf8))
        // An unknown block or a size past the end is refused.
        #expect(Self.decode(Array("bv4?".utf8) + ([0, 0, 0, 0] as [UInt8]), capacity: 3, .lz4).isEmpty)
        var short: [UInt8] = Array("bv4-".utf8)
        short += [9, 0, 0, 0] as [UInt8]
        short += Array("abc".utf8)
        #expect(Self.decode(short, capacity: 9, .lz4).isEmpty)
    }

    @Test func lzfseRoundTripsWhereAvailable() throws {
        let raw = Self.sample(100_000)
        guard BlockCompression.hasLZFSE else {
            #expect(Self.encode(raw, .lzfse) == nil)
            return
        }
        let packed = try #require(Self.encode(raw, .lzfse))
        #expect(packed.count < raw.count)
        #expect(Self.decode(packed, capacity: raw.count + 1, .lzfse) == raw)
        let row = try #require(RoadAreaPacking.pack(Data(raw)))
        #expect(RoadAreaPacking.unpack(codec: RoadAreaPacking.lzfse, rawSize: raw.count, row) == Data(raw))
    }

    #if canImport(Compression)
    /// What the Compression framework writes, `AppleLZ4Stream` reads, and the other way round: so the
    /// hosted packs made on a Mac read on Windows, and blocks written on Windows read on a Mac.
    @Test(arguments: [1, 13, 4_096, 70_000, (1 << 20) * 3 + 17])
    func lz4AgreesWithTheFramework(count: Int) throws {
        let raw = Self.sample(count, seed: UInt64(count))
        let capacity = raw.count + raw.count / 255 + 64
        var apple = [UInt8](repeating: 0, count: capacity)
        let written = raw.withUnsafeBufferPointer { source in
            apple.withUnsafeMutableBufferPointer { compression_encode_buffer($0.baseAddress!, capacity, source.baseAddress!, raw.count, nil, COMPRESSION_LZ4) }
        }
        try #require(written > 0)
        var back = [UInt8](repeating: 0, count: raw.count)
        let read = apple.prefix(written).withUnsafeBytes { source in back.withUnsafeMutableBytes { AppleLZ4Stream.decode(source, into: $0) } }
        #expect(read == raw.count && back == raw)

        var own = [UInt8](repeating: 0, count: capacity)
        let ownWritten = raw.withUnsafeBytes { source in own.withUnsafeMutableBytes { AppleLZ4Stream.encode(source, into: $0) } }
        try #require(ownWritten > 0)
        var fromFramework = [UInt8](repeating: 0, count: raw.count + 1)
        let frameworkRead = own.withUnsafeBufferPointer { source in
            fromFramework.withUnsafeMutableBufferPointer { compression_decode_buffer($0.baseAddress!, raw.count + 1, source.baseAddress!, ownWritten, nil, COMPRESSION_LZ4) }
        }
        #expect(frameworkRead == raw.count && Array(fromFramework.prefix(raw.count)) == raw)
    }
    #endif
}
