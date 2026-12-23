import Foundation

/// One gzip member (RFC 1952 around RFC 1951 deflate), read the way zlib's
/// `inflateInit2(MAX_WBITS + 16)` + `inflate` loop in `OSMFileContents` reads it.
/// The Mac build keeps calling zlib; this is the stand-in where the `zlib`
/// module is missing (Windows, Linux). Pure Swift, so it cannot clash with
/// the zlib copy Foundation links on those platforms.
enum GzipInflater {
    enum Failure: Error, Equatable {
        /// Not gzip, damaged, bad checksum, or bytes after the member.
        case format
        /// More than `limit` bytes would come out.
        case size
    }

    /// - Parameters:
    ///   - limit: the most bytes to return.
    ///   - peek: return the first `limit` bytes (or what a cut-off file holds)
    ///     without asking for the trailer; zlib's prefix read does the same.
    static func member(_ data: Data, limit: Int, peek: Bool) throws -> Data {
        let input = [UInt8](data)
        var reader = Reader(input: input, limit: limit, peek: peek)
        do {
            try reader.run()
        } catch Stop.truncated {
            guard peek else { throw Failure.format }
        } catch Stop.limitReached {
            // Only a prefix read stops here.
        }
        if !peek && reader.output.isEmpty { throw Failure.format }
        return Data(reader.output.prefix(limit))
    }

    /// A zlib stream (RFC 1950: two header bytes, deflate, an Adler-32 this does not check), as TIFF's Deflate strips hold it.
    static func zlibStream(_ data: Data, limit: Int) throws -> Data {
        var reader = Reader(input: [UInt8](data), limit: limit, peek: true)
        reader.zlib = true
        do { try reader.run() } catch Stop.truncated { throw Failure.format } catch Stop.limitReached {}
        return Data(reader.output.prefix(limit))
    }

    fileprivate enum Stop: Error { case truncated, limitReached }

    fileprivate struct Reader {
        let input: [UInt8]
        let limit: Int
        let peek: Bool
        var position = 0
        var bits: UInt64 = 0
        var bitCount = 0
        var output: [UInt8] = []
        var nextCancellationCheck = 1 << 16
        var zlib = false

        init(input: [UInt8], limit: Int, peek: Bool) {
            self.input = input
            self.limit = limit
            self.peek = peek
            output.reserveCapacity(min(limit, max(input.count * 4, 1 << 16)))
        }

        mutating func run() throws {
            let headerStart = position
            if zlib { guard try byte() & 0x0F == 8 else { throw Failure.format }; _ = try byte() } else { try readHeader(from: headerStart) }
            var final = false
            while !final {
                final = try take(1) == 1
                switch try take(2) {
                case 0: try storedBlock()
                case 1: try huffmanBlock(Self.fixedLiteral, Self.fixedDistance)
                case 2:
                    let (literal, distance) = try dynamicTables()
                    try huffmanBlock(literal, distance)
                default: throw Failure.format
                }
            }
            if zlib { return }
            alignToByte()
            let crc = try UInt32(byte()) | UInt32(byte()) << 8 | UInt32(byte()) << 16 | UInt32(byte()) << 24
            let size = try UInt32(byte()) | UInt32(byte()) << 8 | UInt32(byte()) << 16 | UInt32(byte()) << 24
            guard crc == CRC32.checksum(output), size == UInt32(truncatingIfNeeded: output.count) else { throw Failure.format }
            if !peek && position != input.count { throw Failure.format }
        }

        // MARK: Header

        mutating func readHeader(from start: Int) throws {
            guard try byte() == 0x1f, try byte() == 0x8b, try byte() == 8 else { throw Failure.format }
            let flags = try byte()
            guard flags & 0xE0 == 0 else { throw Failure.format }
            for _ in 0..<6 { _ = try byte() } // mtime, xfl, os
            if flags & 0x04 != 0 {
                let length = try Int(byte()) | Int(byte()) << 8
                for _ in 0..<length { _ = try byte() }
            }
            if flags & 0x08 != 0 { while try byte() != 0 {} }
            if flags & 0x10 != 0 { while try byte() != 0 {} }
            if flags & 0x02 != 0 {
                let expected = CRC32.checksum(input[start..<position]) & 0xFFFF
                let stored = try UInt32(byte()) | UInt32(byte()) << 8
                guard stored == expected else { throw Failure.format }
            }
        }

        // MARK: Bits

        mutating func byte() throws -> UInt8 {
            guard position < input.count else { throw Stop.truncated }
            defer { position += 1 }
            return input[position]
        }

        @inline(__always)
        mutating func refill() {
            while bitCount <= 56 && position < input.count {
                bits |= UInt64(input[position]) << UInt64(bitCount)
                position += 1
                bitCount += 8
            }
        }

        @inline(__always)
        mutating func take(_ count: Int) throws -> Int {
            if count == 0 { return 0 }
            if bitCount < count { refill() }
            guard bitCount >= count else { throw Stop.truncated }
            let value = Int(bits & ((1 << UInt64(count)) - 1))
            bits >>= UInt64(count)
            bitCount -= count
            return value
        }

        /// Give back whole bytes still in the bit buffer and drop the partial one.
        mutating func alignToByte() {
            position -= bitCount / 8
            bits = 0
            bitCount = 0
        }

        // MARK: Blocks

        mutating func storedBlock() throws {
            alignToByte()
            let length = try Int(byte()) | Int(byte()) << 8
            let complement = try Int(byte()) | Int(byte()) << 8
            guard length == ~complement & 0xFFFF else { throw Failure.format }
            for _ in 0..<length {
                let value = try byte()
                try emit(value)
            }
        }

        @inline(__always)
        mutating func emit(_ value: UInt8) throws {
            output.append(value)
            try checkOutput()
        }

        @inline(__always)
        mutating func checkOutput() throws {
            if output.count > limit {
                if peek { throw Stop.limitReached }
                throw Failure.size
            }
            if peek && output.count == limit { throw Stop.limitReached }
            if output.count >= nextCancellationCheck {
                nextCancellationCheck += 1 << 16
                try Task.checkCancellation()
            }
        }

        mutating func decode(_ table: HuffmanTable) throws -> Int {
            if bitCount < table.bits { refill() }
            let entry = table.entries[Int(bits & table.mask)]
            let length = Int(entry & 0xF)
            guard length > 0 else {
                if bitCount < table.bits && position >= input.count { throw Stop.truncated }
                throw Failure.format
            }
            guard length <= bitCount else { throw Stop.truncated }
            bits >>= UInt64(length)
            bitCount -= length
            return Int(entry >> 4)
        }

        mutating func huffmanBlock(_ literal: HuffmanTable, _ distance: HuffmanTable) throws {
            while true {
                let symbol = try decode(literal)
                if symbol < 256 {
                    try emit(UInt8(symbol))
                    continue
                }
                if symbol == 256 { return }
                let lengthIndex = symbol - 257
                guard lengthIndex < 29 else { throw Failure.format }
                let length = Self.lengthBase[lengthIndex] + (try take(Self.lengthExtra[lengthIndex]))
                let distanceSymbol = try decode(distance)
                guard distanceSymbol < 30 else { throw Failure.format }
                let back = Self.distanceBase[distanceSymbol] + (try take(Self.distanceExtra[distanceSymbol]))
                guard back <= output.count else { throw Failure.format }
                let room = peek ? limit - output.count : length
                let copy = min(length, room)
                var from = output.count - back
                for _ in 0..<copy {
                    output.append(output[from])
                    from += 1
                }
                if copy < length { throw Stop.limitReached }
                try checkOutput()
            }
        }

        static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

        mutating func dynamicTables() throws -> (HuffmanTable, HuffmanTable) {
            let literalCount = try take(5) + 257
            let distanceCount = try take(5) + 1
            let codeLengthCount = try take(4) + 4
            guard literalCount <= 286, distanceCount <= 30 else { throw Failure.format }
            var codeLengthLengths = [UInt8](repeating: 0, count: 19)
            for index in 0..<codeLengthCount {
                codeLengthLengths[Self.codeLengthOrder[index]] = UInt8(try take(3))
            }
            let codeLengthTable = try HuffmanTable(lengths: codeLengthLengths, allowIncompleteSingle: false)
            var lengths: [UInt8] = []
            lengths.reserveCapacity(literalCount + distanceCount)
            while lengths.count < literalCount + distanceCount {
                let symbol = try decode(codeLengthTable)
                switch symbol {
                case 0..<16: lengths.append(UInt8(symbol))
                case 16:
                    guard let previous = lengths.last else { throw Failure.format }
                    let repeatCount = 3 + (try take(2))
                    guard lengths.count + repeatCount <= literalCount + distanceCount else { throw Failure.format }
                    lengths += repeatElement(previous, count: repeatCount)
                case 17, 18:
                    let repeatCount = symbol == 17 ? 3 + (try take(3)) : 11 + (try take(7))
                    guard lengths.count + repeatCount <= literalCount + distanceCount else { throw Failure.format }
                    lengths += repeatElement(0, count: repeatCount)
                default: throw Failure.format
                }
            }
            guard lengths[256] != 0 else { throw Failure.format }
            let literal = try HuffmanTable(lengths: Array(lengths[0..<literalCount]), allowIncompleteSingle: true)
            let distance = try HuffmanTable(lengths: Array(lengths[literalCount...]), allowIncompleteSingle: true)
            return (literal, distance)
        }

        static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
        static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
        static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
        static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

        static let fixedLiteral: HuffmanTable = {
            var lengths = [UInt8](repeating: 8, count: 288)
            for index in 144..<256 { lengths[index] = 9 }
            for index in 256..<280 { lengths[index] = 7 }
            // swiftlint:disable:next force_try
            return try! HuffmanTable(lengths: lengths, allowIncompleteSingle: false)
        }()
        static let fixedDistance: HuffmanTable = {
            // swiftlint:disable:next force_try
            try! HuffmanTable(lengths: [UInt8](repeating: 5, count: 32), allowIncompleteSingle: false)
        }()
    }

    /// A single-level lookup table indexed by the next `bits` input bits
    /// (deflate stores Huffman codes most significant bit first, so each code is
    /// placed bit-reversed). Entry = symbol << 4 | code length; 0 = no code.
    fileprivate struct HuffmanTable: Sendable {
        let entries: [UInt32]
        let bits: Int
        let mask: UInt64

        init(lengths: [UInt8], allowIncompleteSingle: Bool) throws {
            var counts = [Int](repeating: 0, count: 16)
            for length in lengths { counts[Int(length)] += 1 }
            counts[0] = 0
            let maxLength = (1...15).last { counts[$0] > 0 } ?? 0
            // zlib's inflate_table: over-subscribed is an error; incomplete is
            // allowed only for a lone one-bit code (or no codes) in lit/len and distance.
            var left = 1
            for length in 1...15 {
                left <<= 1
                left -= counts[length]
                guard left >= 0 else { throw Failure.format }
            }
            if left > 0 && maxLength > 0 && !(allowIncompleteSingle && maxLength == 1) { throw Failure.format }
            let tableBits = max(maxLength, 1)
            var entries = [UInt32](repeating: 0, count: 1 << tableBits)
            var next = [Int](repeating: 0, count: 16)
            var code = 0
            for length in 1...15 {
                code = (code + counts[length - 1]) << 1
                next[length] = code
            }
            for (symbol, lengthByte) in lengths.enumerated() where lengthByte > 0 {
                let length = Int(lengthByte)
                let value = next[length]
                next[length] += 1
                var reversed = 0
                for bit in 0..<length where value & (1 << bit) != 0 { reversed |= 1 << (length - 1 - bit) }
                let entry = UInt32(symbol) << 4 | UInt32(length)
                var index = reversed
                while index < entries.count {
                    entries[index] = entry
                    index += 1 << length
                }
            }
            self.entries = entries
            self.bits = tableBits
            self.mask = (1 << UInt64(tableBits)) - 1
        }
    }
}

enum CRC32 {
    static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 != 0 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func checksum<C: Collection>(_ bytes: C) -> UInt32 where C.Element == UInt8 {
        var crc: UInt32 = 0xFFFF_FFFF
        let table = Self.table
        for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}
