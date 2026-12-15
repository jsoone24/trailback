import Foundation

/// Negative hint for already parsed, hash-verified OSM. In OSM a "ferry=yes"
/// key is common on roads near a dock; it does not supply a route=ferry shape.
/// Ambiguous encodings/attributes fall through to the authoritative XML parser.
enum RetainedFerryTagHint {
    static func mayContainFerryValue(_ data: Data) -> Bool {
        let header = String(decoding: data.prefix(256), as: UTF8.self).lowercased()
        guard header.hasPrefix("<?xml "), let end = header.range(of: "?>"),
              ["encoding=\"utf-8\"", "encoding='utf-8'"].contains(where: { header[..<end.lowerBound].contains($0) }) else { return true }
        let target = Set("ferry".utf8.map(Int.init))
        let ref = Data("&#".utf8)
        var cursor = data.startIndex
        while let hit = data.range(of: ref, in: cursor..<data.endIndex) {
            let start = hit.upperBound
            guard let end = data[start..<min(data.endIndex, start + 32)].firstIndex(of: 59) else { return true }
            let token = data[start..<end]
            let hex = token.first == 120
            let digits = hex ? token.dropFirst() : token[...]
            guard let value = Int(String(decoding: digits, as: UTF8.self), radix: hex ? 16 : 10), !target.contains(value) else { return true }
            cursor = end + 1
        }
        func space(_ b: UInt8) -> Bool { b == 32 || b == 9 || b == 10 || b == 13 }
        for quote in ["\"ferry\"", "'ferry'"] {
            let needle = Data(quote.utf8)
            cursor = data.startIndex
            while let hit = data.range(of: needle, in: cursor..<data.endIndex) {
                var i = hit.lowerBound
                while i > data.startIndex && space(data[i-1]) { i -= 1 }
                guard i > data.startIndex, data[i-1] == 61 else { return true }
                i -= 1
                while i > data.startIndex && space(data[i-1]) { i -= 1 }
                // Only discard a literal proved to be the k attribute. Any
                // other occurrence (including a relation tag's value) may matter.
                guard i >= data.startIndex + 2, data[i-1] == 107, space(data[i-2]) else { return true }
                cursor = hit.upperBound
            }
        }
        return false
    }
}
