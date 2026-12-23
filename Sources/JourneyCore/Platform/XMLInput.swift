import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Where the core's XML parsers get their `XMLParser`.
///
/// Off Apple platforms `XMLParser` is swift-corelibs-foundation's, over libxml2, and it crashes the whole
/// process on a processing instruction that has a target but no data, such as `<?x?>` (a null string
/// reaches `strlen`). There a space goes after such a target before parsing: `<?x ?>` is the same
/// instruction, so the document reads as it does on a Mac, and lines keep their numbers.
enum XMLInput {
    static func parser(_ data: Data) -> XMLParser { XMLParser(data: prepared(data)) }

    static func prepared(_ data: Data) -> Data {
        #if canImport(FoundationXML)
        let bare = data.withUnsafeBytes { bareInstructionEnds(UnsafeRawBufferPointer($0)) }
        guard !bare.isEmpty else { return data }
        var out = Data(capacity: data.count + bare.count)
        var from = data.startIndex
        for end in bare {
            let at = data.startIndex + end
            out.append(data[from..<at]); out.append(0x20)
            from = at
        }
        out.append(data[from...])
        return out
        #else
        return data
        #endif
    }

    /// Offsets of the `?>` that closes each `<?target?>` written with nothing after its target.
    static func bareInstructionEnds(_ bytes: UnsafeRawBufferPointer) -> [Int] {
        var ends: [Int] = []
        var i = 0
        let count = bytes.count
        while i + 1 < count {
            guard bytes[i] == UInt8(ascii: "<"), bytes[i + 1] == UInt8(ascii: "?") else { i += 1; continue }
            var j = i + 2
            while j < count {
                let byte = bytes[j]
                if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == UInt8(ascii: "?") || byte == UInt8(ascii: ">") { break }
                j += 1
            }
            if j > i + 2, j + 1 < count, bytes[j] == UInt8(ascii: "?"), bytes[j + 1] == UInt8(ascii: ">") { ends.append(j) }
            i = max(i + 2, j)
        }
        return ends
    }
}
