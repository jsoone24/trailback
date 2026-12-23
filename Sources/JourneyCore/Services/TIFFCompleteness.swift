import Foundation

/// Known TIFF/BigTIFF IFD/value and image-strip extents, without decompressing pixels or private tags.
enum TIFFCompleteness {
    private struct Field {
        let type: UInt64
        let count: UInt64
        let width: UInt64
        let offset: UInt64
    }
    private static let widths: [UInt64: UInt64] = [1:1, 2:1, 3:2, 4:4, 5:8, 6:1, 7:1, 8:2, 9:4, 10:8, 11:4, 12:8, 13:4, 16:8, 17:8, 18:8]

    static func check(_ url: URL) throws { try check(reader: ImageContainerReader(url, format: "TIFF")) }
    static func check(_ data: Data) throws { try check(reader: ImageContainerReader(data, format: "TIFF")) }

    private static func check(reader: ImageContainerReader) throws {
        let signature = try reader.read(at: 0, count: 2)
        guard signature == Data([73,73]) || signature == Data([77,77]) else { throw invalid }
        let little = signature[0] == 73
        let magic = try reader.integer(at: 2, count: 2, littleEndian: little)
        guard magic == 42 || magic == 43 else { throw invalid }
        let wide = magic == 43, pointerWidth = wide ? 8 : 4
        if wide {
            guard try reader.integer(at: 4, count: 2, littleEndian: little) == 8,
                  try reader.integer(at: 6, count: 2, littleEndian: little) == 0 else { throw invalid }
        }
        let first = try reader.integer(at: wide ? 8 : 4, count: pointerWidth, littleEndian: little)
        guard first != 0 else { throw invalid }
        var pending = [first], visited = Set<UInt64>()
        let countWidth: UInt64 = wide ? 8 : 2, entryWidth: UInt64 = wide ? 20 : 12
        while let ifd = pending.popLast() {
            try Task.checkCancellation()
            if ifd == 0 || visited.contains(ifd) { continue }
            guard visited.count < 1024 else { throw invalid }
            visited.insert(ifd)
            let count = try reader.integer(at: ifd, count: Int(countWidth), littleEndian: little)
            guard count <= 65_536 else { throw invalid }
            try reader.requireRange(ifd, countWidth + count * entryWidth + UInt64(pointerWidth))
            var fields: [UInt64: Field] = [:]
            for index in 0..<count {
                let start = ifd + countWidth + index * entryWidth
                let tag = try reader.integer(at: start, count: 2, littleEndian: little)
                let type = try reader.integer(at: start + 2, count: 2, littleEndian: little)
                guard let width = widths[type] else { continue } // Private extensions remain the native decoder's concern.
                let elements = try reader.integer(at: start + 4, count: pointerWidth, littleEndian: little)
                let (bytes, overflow) = elements.multipliedReportingOverflow(by: width)
                guard !overflow else { throw invalid }
                let inline = start + (wide ? 12 : 8)
                let offset = bytes <= UInt64(pointerWidth) ? inline : try reader.integer(at: inline, count: pointerWidth, littleEndian: little)
                try reader.requireRange(offset, bytes)
                fields[tag] = Field(type: type, count: elements, width: width, offset: offset)
            }
            for (offsetTag, lengthTag): (UInt64, UInt64) in [(273,279), (324,325), (513,514)] {
                guard let offsets = fields[offsetTag], let lengths = fields[lengthTag] else { continue }
                guard offsets.count == lengths.count else { throw invalid }
                let positions = try values(offsets, reader: reader, little: little)
                let sizes = try values(lengths, reader: reader, little: little)
                for (position, size) in zip(positions, sizes) { try reader.requireRange(position, size) }
            }
            for tag: UInt64 in [330, 34665, 34853] {
                guard let field = fields[tag] else { continue }
                guard field.count <= 1024 else { throw invalid }
                let pointers = try values(field, reader: reader, little: little)
                guard pending.count + pointers.count <= 1024 else { throw invalid }
                pending.append(contentsOf: pointers)
            }
            let next = try reader.integer(at: ifd + countWidth + count * entryWidth, count: pointerWidth, littleEndian: little)
            if next != 0 { pending.append(next) }
        }
    }

    private static var invalid: ImageContainerCompleteness.ReadError { .invalid("TIFF") }
    private static func values(_ field: Field, reader: ImageContainerReader, little: Bool) throws -> [UInt64] {
        guard [1, 3, 4, 13, 16, 18].contains(field.type), field.count <= 1_048_576 else { throw invalid }
        var values: [UInt64] = []
        values.reserveCapacity(Int(field.count))
        for index in 0..<field.count {
            values.append(try reader.integer(at: field.offset + index * field.width, count: Int(field.width), littleEndian: little))
        }
        return values
    }
}
