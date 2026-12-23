import Foundation
#if canImport(Compression)
import Compression
#elseif canImport(CLZFSE)
import CLZFSE
#endif

/// One-shot compression of a whole buffer, as Apple's `compression_encode_buffer` and
/// `compression_decode_buffer` do it, for the two formats the core keeps on disk:
///
/// - `.lzfse`: road areas packed in the library's road cache (`RoadAreaPacking`) and the bundled
///   time zone index (`WorldTimeZones.jtz.lzfse`).
/// - `.lz4`: blocks of the offline road and place stores and of the hosted packs on GitHub Releases.
///   This is Apple's LZ4 *stream* (`bv41` compressed blocks, `bv4-` stored blocks, a `bv4$` end
///   mark around plain LZ4 blocks), not the LZ4 frame format of the `lz4` tool.
///
/// On Apple platforms both go straight to the Compression framework, exactly as before. Elsewhere LZ4
/// is read and written by `AppleLZ4Stream` below, and LZFSE by Apple's open-source reference library
/// when the build has it (`CLZFSE`); without it LZFSE neither packs (callers then keep the raw bytes,
/// which every reader accepts) nor unpacks (0 bytes, as for damaged input).
///
/// Both functions follow the framework's contract: they return the number of bytes written to
/// `destination`, 0 on failure; decoding stops when `destination` is full, so a caller that wants to
/// catch a stream longer than expected passes one byte more than it expects.
enum BlockCompression {
    enum Algorithm: Sendable { case lzfse, lz4 }

    static func encode(_ source: UnsafeRawBufferPointer, into destination: UnsafeMutableRawBufferPointer, _ algorithm: Algorithm) -> Int {
        guard let input = source.baseAddress, let output = destination.baseAddress, source.count > 0, destination.count > 0 else { return 0 }
        #if canImport(Compression)
        return compression_encode_buffer(output.assumingMemoryBound(to: UInt8.self), destination.count,
            input.assumingMemoryBound(to: UInt8.self), source.count, nil, algorithm.apple)
        #else
        switch algorithm {
        case .lz4: return AppleLZ4Stream.encode(source, into: destination)
        case .lzfse:
            #if canImport(CLZFSE)
            return lzfse_encode_buffer(output.assumingMemoryBound(to: UInt8.self), destination.count,
                input.assumingMemoryBound(to: UInt8.self), source.count, nil)
            #else
            return 0
            #endif
        }
        #endif
    }

    static func decode(_ source: UnsafeRawBufferPointer, into destination: UnsafeMutableRawBufferPointer, _ algorithm: Algorithm) -> Int {
        guard let input = source.baseAddress, let output = destination.baseAddress, source.count > 0, destination.count > 0 else { return 0 }
        #if canImport(Compression)
        return compression_decode_buffer(output.assumingMemoryBound(to: UInt8.self), destination.count,
            input.assumingMemoryBound(to: UInt8.self), source.count, nil, algorithm.apple)
        #else
        switch algorithm {
        case .lz4: return AppleLZ4Stream.decode(source, into: destination)
        case .lzfse:
            #if canImport(CLZFSE)
            return lzfse_decode_buffer(output.assumingMemoryBound(to: UInt8.self), destination.count,
                input.assumingMemoryBound(to: UInt8.self), source.count, nil)
            #else
            return 0
            #endif
        }
        #endif
    }

    /// Whether this build can write and read `.lzfse` (always on Apple platforms).
    static var hasLZFSE: Bool {
        #if canImport(Compression) || canImport(CLZFSE)
        return true
        #else
        return false
        #endif
    }
}

#if canImport(Compression)
private extension BlockCompression.Algorithm {
    var apple: compression_algorithm {
        switch self {
        case .lzfse: COMPRESSION_LZFSE
        case .lz4: COMPRESSION_LZ4
        }
    }
}
#endif

/// Apple's LZ4 stream, as `COMPRESSION_LZ4` writes it: a run of blocks, each `bv41` + raw size
/// (UInt32 LE) + packed size (UInt32 LE) + one LZ4 block, or `bv4-` + size (UInt32 LE) + the bytes as
/// they are, then `bv4$` (a stream that stops after a whole block without it reads as far as it goes,
/// as the framework reads it). Matches may reach back into earlier blocks of the same stream. Used where the
/// Compression framework is missing; on Apple platforms it only runs in tests, against the framework.
enum AppleLZ4Stream {
    static let compressedMagic: [UInt8] = Array("bv41".utf8)
    static let storedMagic: [UInt8] = Array("bv4-".utf8)
    static let endMagic: [UInt8] = Array("bv4$".utf8)
    /// The most raw bytes one written block covers (Apple's encoder uses the same order of size).
    static let blockSize = 1 << 20

    // MARK: Reading

    static func decode(_ source: UnsafeRawBufferPointer, into destination: UnsafeMutableRawBufferPointer) -> Int {
        let input = source.bindMemory(to: UInt8.self), output = destination.bindMemory(to: UInt8.self)
        var at = 0, written = 0
        func magic(_ expected: [UInt8]) -> Bool {
            at + 4 <= input.count && input[at] == expected[0] && input[at + 1] == expected[1] && input[at + 2] == expected[2] && input[at + 3] == expected[3]
        }
        func le32(_ offset: Int) -> Int? {
            guard offset + 4 <= input.count else { return nil }
            return Int(input[offset]) | Int(input[offset + 1]) << 8 | Int(input[offset + 2]) << 16 | Int(input[offset + 3]) << 24
        }
        while at < input.count {
            if magic(endMagic) { return written }
            if magic(storedMagic) {
                guard let size = le32(at + 4), at + 8 + size <= input.count else { return 0 }
                let room = min(size, output.count - written)
                for index in 0..<room { output[written + index] = input[at + 8 + index] }
                written += room
                if room < size { return written }
                at += 8 + size
            } else if magic(compressedMagic) {
                guard let rawSize = le32(at + 4), let packedSize = le32(at + 8), at + 12 + packedSize <= input.count else { return 0 }
                let limit = min(written + rawSize, output.count)
                guard let end = block(input, from: at + 12, to: at + 12 + packedSize, output, start: written, limit: limit) else { return 0 }
                if limit < written + rawSize { return limit }
                guard end == written + rawSize else { return 0 }
                written = end
                at += 12 + packedSize
            } else {
                return 0
            }
        }
        // No end mark: what was read stands, as the Compression framework gives it on a Mac.
        return written
    }

    /// One LZ4 block from `input[from..<to]` into `output[start...]`, stopping once `limit` bytes of
    /// output are reached. The output length, or nil for a malformed block.
    private static func block(_ input: UnsafeBufferPointer<UInt8>, from: Int, to: Int,
                              _ output: UnsafeMutableBufferPointer<UInt8>, start: Int, limit: Int) -> Int? {
        var at = from, out = start
        func length(_ initial: Int) -> Int? {
            var value = initial
            guard initial == 15 else { return value }
            while true {
                guard at < to else { return nil }
                let byte = Int(input[at]); at += 1
                value += byte
                if byte != 255 { return value }
            }
        }
        while at < to {
            let token = Int(input[at]); at += 1
            guard let literals = length(token >> 4), at + literals <= to else { return nil }
            for index in 0..<literals {
                guard out < limit else { return out }
                output[out] = input[at + index]; out += 1
            }
            at += literals
            if at == to { return out } // the last sequence holds literals only
            guard at + 2 <= to else { return nil }
            let offset = Int(input[at]) | Int(input[at + 1]) << 8; at += 2
            guard offset > 0, offset <= out else { return nil }
            guard let extra = length(token & 15) else { return nil }
            let match = extra + 4
            for _ in 0..<match {
                guard out < limit else { return out }
                output[out] = output[out - offset]; out += 1
            }
        }
        return out
    }

    // MARK: Writing

    static func encode(_ source: UnsafeRawBufferPointer, into destination: UnsafeMutableRawBufferPointer) -> Int {
        let input = source.bindMemory(to: UInt8.self), output = destination.bindMemory(to: UInt8.self)
        var written = 0
        func put(_ bytes: [UInt8]) -> Bool {
            guard written + bytes.count <= output.count else { return false }
            for byte in bytes { output[written] = byte; written += 1 }
            return true
        }
        func le32(_ value: Int) -> [UInt8] { [UInt8(value & 0xff), UInt8(value >> 8 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 24 & 0xff)] }
        var blockStart = 0
        while blockStart < input.count {
            let blockEnd = min(blockStart + blockSize, input.count)
            let packed = block(input, blockStart..<blockEnd)
            if packed.count < blockEnd - blockStart {
                guard put(compressedMagic + le32(blockEnd - blockStart) + le32(packed.count) + packed) else { return 0 }
            } else {
                guard put(storedMagic + le32(blockEnd - blockStart) + Array(input[blockStart..<blockEnd])) else { return 0 }
            }
            blockStart = blockEnd
        }
        return put(endMagic) ? written : 0
    }

    /// A plain greedy LZ4 block of `input[range]` (matches stay inside the block). It keeps the format's
    /// end rules: the last five bytes are literals and no match starts in the last twelve.
    static func block(_ input: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(range.count / 2 + 16)
        let hashBits = 16
        var table = [Int](repeating: -1, count: 1 << hashBits)
        func word(_ index: Int) -> UInt32 {
            UInt32(input[index]) | UInt32(input[index + 1]) << 8 | UInt32(input[index + 2]) << 16 | UInt32(input[index + 3]) << 24
        }
        func hash(_ value: UInt32) -> Int { Int((value &* 2_654_435_761) >> UInt32(32 - hashBits)) }
        func putLength(_ value: Int) {
            var rest = value
            while rest >= 255 { out.append(255); rest -= 255 }
            out.append(UInt8(rest))
        }
        func sequence(literals: Range<Int>, offset: Int, matchLength: Int) {
            let literalCount = literals.count
            let literalNibble = min(literalCount, 15)
            let matchNibble = matchLength < 0 ? 0 : min(matchLength - 4, 15)
            out.append(UInt8(literalNibble << 4 | matchNibble))
            if literalCount >= 15 { putLength(literalCount - 15) }
            out.append(contentsOf: input[literals])
            guard matchLength >= 0 else { return }
            out.append(UInt8(offset & 0xff)); out.append(UInt8(offset >> 8 & 0xff))
            if matchLength - 4 >= 15 { putLength(matchLength - 4 - 15) }
        }
        let end = range.upperBound
        let matchStartLimit = end - 12, matchEndLimit = end - 5
        var anchor = range.lowerBound, at = range.lowerBound
        while at < matchStartLimit {
            let value = word(at), slot = hash(value)
            let candidate = table[slot]
            table[slot] = at
            guard candidate >= range.lowerBound, at - candidate <= 65_535, word(candidate) == value else { at += 1; continue }
            var length = 4
            while at + length < matchEndLimit, input[candidate + length] == input[at + length] { length += 1 }
            sequence(literals: anchor..<at, offset: at - candidate, matchLength: length)
            at += length
            anchor = at
        }
        sequence(literals: anchor..<end, offset: 0, matchLength: -1)
        return out
    }
}
