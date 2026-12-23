import Foundation

/// A record type that can be read from its stored JSON row without `JSONDecoder`.
///
/// `fastDecode` gives the value only when the row is plain: the keys it knows, each value of the kind the type
/// declares, no escaped text, no repeated key. Anything else (a missing required key, a value of another kind,
/// an escape, an invalid UTF-8 byte, trailing text) gives nil, and the caller decodes the row with `JSONDecoder`
/// as before, which then answers (or throws) exactly as it did. A value this returns equals the one `JSONDecoder` gives.
protocol FastRowDecodable: Decodable {
    static func fastDecode(_ row: Data) -> Self?
}

/// With TRAILBACK_SNAPSHOT_TRACE, how many rows the hand readers handed to `JSONDecoder` (`decodeRow`) and how many values
/// inside a row they decoded that way (`RowScanner.decoded`), by type, since the last trace line printed them.
enum FastRowFallbacks {
    static let on = ProcessInfo.processInfo.environment["TRAILBACK_SNAPSHOT_TRACE"] != nil
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counts: [String: Int] = [:]
    static func note(_ kind: String) {
        guard on else { return }
        lock.lock(); counts[kind, default: 0] += 1; lock.unlock()
    }
    /// The counts, as lines, and forgets them.
    static func take() -> [String] {
        guard on else { return [] }
        lock.lock(); defer { lock.unlock() }
        let lines = counts.sorted { $0.key < $1.key }.map { "fast-rows fallback kind=\($0.key) count=\($0.value)" }
        counts = [:]
        return lines
    }
}

extension Database {
    /// TRAILBACK_FAST_ROWS=0 turns every hand-written row reader off (rows go to `JSONDecoder`), to tell a fault in them from one elsewhere.
    static let fastRowsEnabled = ProcessInfo.processInfo.environment["TRAILBACK_FAST_ROWS"] != "0"
    /// The row decoded by the type's own fast reader when it has one and the row is plain, else by `decoder`.
    static func decodeRow<T: Decodable>(_ type: T.Type, with decoder: JSONDecoder, _ row: Data) throws -> T {
        if fastRowsEnabled, let fast = type as? any FastRowDecodable.Type {
            if let value = fast.fastDecode(row) as? T { return value }
            FastRowFallbacks.note("row:\(String(describing: type))")
        }
        return try decoder.decode(type, from: row)
    }
}

/// A forward reader over one JSON object's bytes, for flat records. Every method returns false/nil
/// where the bytes are not what was asked for; none throws.
struct RowScanner {
    private let bytes: UnsafeRawBufferPointer
    private(set) var position = 0
    init(_ bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

    private var current: UInt8? { position < bytes.count ? bytes[position] : nil }
    private mutating func skipSpace() {
        while position < bytes.count, bytes[position] == 0x20 || bytes[position] == 0x0A || bytes[position] == 0x0D || bytes[position] == 0x09 { position += 1 }
    }
    private mutating func take(_ byte: UInt8) -> Bool {
        skipSpace()
        guard current == byte else { return false }
        position += 1; return true
    }
    /// Nothing but space is left.
    mutating func atEnd() -> Bool { skipSpace(); return position == bytes.count }

    /// Reads `{ "key": value, … }`: `value` is called with the key's bytes and must read that key's value
    /// (and return true) or return false for a key it did not read to stop. A key is plain ASCII with no escape.
    mutating func object(_ value: (UnsafeRawBufferPointer, inout RowScanner) -> Bool) -> Bool {
        guard take(UInt8(ascii: "{")) else { return false }
        if take(UInt8(ascii: "}")) { return true }
        while true {
            skipSpace()
            guard current == UInt8(ascii: "\"") else { return false }
            position += 1
            let start = position
            while position < bytes.count, bytes[position] != UInt8(ascii: "\"") {
                if bytes[position] == UInt8(ascii: "\\") || bytes[position] < 0x20 { return false }
                position += 1
            }
            guard position < bytes.count else { return false }
            let key = UnsafeRawBufferPointer(rebasing: bytes[start..<position])
            position += 1
            guard take(UInt8(ascii: ":")), value(key, &self) else { return false }
            if take(UInt8(ascii: ",")) { continue }
            return take(UInt8(ascii: "}"))
        }
    }

    mutating func string() -> String? {
        skipSpace()
        guard current == UInt8(ascii: "\"") else { return nil }
        let opening = position
        position += 1
        let start = position
        var escaped = false
        while position < bytes.count, bytes[position] != UInt8(ascii: "\"") {
            if bytes[position] < 0x20 { return nil }
            if bytes[position] == UInt8(ascii: "\\") { escaped = true; position += 1 }   // the escaped byte is not looked at
            position += 1
        }
        guard position < bytes.count else { return nil }
        let end = position
        if !escaped {
            let text = String(bytes: bytes[start..<end], encoding: .utf8)
            position += 1
            return text
        }
        // An escape (Foundation writes "/" as "\/"): the same text JSONDecoder reads, or nil where it is not plain (a lone surrogate, an unknown escape).
        guard let text = Self.unescaped(bytes[start..<end]) else { position = opening; return nil }
        position += 1
        return text
    }
    private static func unescaped(_ body: Slice<UnsafeRawBufferPointer>) -> String? {
        var out: [UInt8] = []
        out.reserveCapacity(body.count)
        var at = body.startIndex
        func hex4(_ from: Int) -> UInt32? {
            guard from + 4 <= body.endIndex else { return nil }
            var value: UInt32 = 0
            for index in from..<(from + 4) {
                let byte = body[index]
                let digit: UInt32
                switch byte {
                case 0x30...0x39: digit = UInt32(byte - 0x30)
                case 0x41...0x46: digit = UInt32(byte - 0x41 + 10)
                case 0x61...0x66: digit = UInt32(byte - 0x61 + 10)
                default: return nil
                }
                value = value << 4 | digit
            }
            return value
        }
        while at < body.endIndex {
            let byte = body[at]
            if byte != UInt8(ascii: "\\") { out.append(byte); at += 1; continue }
            guard at + 1 < body.endIndex else { return nil }
            switch body[at + 1] {
            case UInt8(ascii: "\""): out.append(0x22); at += 2
            case UInt8(ascii: "\\"): out.append(0x5C); at += 2
            case UInt8(ascii: "/"): out.append(0x2F); at += 2
            case UInt8(ascii: "n"): out.append(0x0A); at += 2
            case UInt8(ascii: "t"): out.append(0x09); at += 2
            case UInt8(ascii: "r"): out.append(0x0D); at += 2
            case UInt8(ascii: "b"): out.append(0x08); at += 2
            case UInt8(ascii: "f"): out.append(0x0C); at += 2
            case UInt8(ascii: "u"):
                guard var scalar = hex4(at + 2) else { return nil }
                at += 6
                if (0xD800..<0xDC00).contains(scalar) {
                    guard at + 1 < body.endIndex, body[at] == UInt8(ascii: "\\"), body[at + 1] == UInt8(ascii: "u"),
                          let low = hex4(at + 2), (0xDC00..<0xE000).contains(low) else { return nil }
                    scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                    at += 6
                }
                guard let unicode = Unicode.Scalar(scalar) else { return nil }
                out.append(contentsOf: Array(String(Character(unicode)).utf8))
            default: return nil
            }
        }
        return String(bytes: out, encoding: .utf8)
    }
    /// null, else a string. The outer nil is "not that"; the inner nil is a null.
    mutating func optionalString() -> String?? {
        skipSpace()
        if isNull() { return .some(nil) }
        guard let text = string() else { return nil }
        return .some(text)
    }
    /// Reads a null if one is next.
    mutating func null() -> Bool { skipSpace(); return isNull() }
    /// Goes back to a `position` read earlier.
    mutating func rewind(to saved: Int) { position = saved }
    /// The bytes of the next value of any kind, passed over; nil where it is not valid JSON.
    mutating func rawValue() -> UnsafeRawBufferPointer? {
        skipSpace()
        let start = position
        guard skip() else { return nil }
        return UnsafeRawBufferPointer(rebasing: bytes[start..<position])
    }
    /// `[ element, … ]`: nil where `element` returns nil or the bytes are not an array.
    mutating func array<T>(_ element: (inout RowScanner) -> T?) -> [T]? {
        guard take(UInt8(ascii: "[")) else { return nil }
        var values: [T] = []
        if take(UInt8(ascii: "]")) { return values }
        while true {
            guard let value = element(&self) else { return nil }
            values.append(value)
            if take(UInt8(ascii: ",")) { continue }
            return take(UInt8(ascii: "]")) ? values : nil
        }
    }
    /// `true` if it is next (a `false` is left for `JSONDecoder`).
    mutating func boolTrue() -> Bool { skipSpace(); return literal("true") }
    /// `true` or `false`.
    mutating func bool() -> Bool? {
        skipSpace()
        if literal("true") { return true }
        if literal("false") { return false }
        return nil
    }
    private mutating func isNull() -> Bool {
        guard position + 4 <= bytes.count, bytes[position] == 0x6E, bytes[position + 1] == 0x75, bytes[position + 2] == 0x6C, bytes[position + 3] == 0x6C else { return false }
        position += 4
        return true
    }
    /// A UUID in its 36-character form, read from the bytes with no `String` in between; any other text goes through `UUID(uuidString:)`.
    mutating func uuid() -> UUID? {
        skipSpace()
        if position + 38 <= bytes.count, bytes[position] == UInt8(ascii: "\""), bytes[position + 37] == UInt8(ascii: "\"") {
            var raw: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
            let ok = withUnsafeMutableBytes(of: &raw) { out -> Bool in
                var index = 0, high: UInt8? = nil
                for offset in 1...36 {
                    let byte = bytes[position + offset]
                    if offset == 9 || offset == 14 || offset == 19 || offset == 24 { if byte != UInt8(ascii: "-") { return false }; continue }
                    let digit: UInt8
                    switch byte {
                    case 0x30...0x39: digit = byte - 0x30
                    case 0x41...0x46: digit = byte - 0x41 + 10
                    case 0x61...0x66: digit = byte - 0x61 + 10
                    default: return false
                    }
                    if let first = high { out[index] = first << 4 | digit; index += 1; high = nil } else { high = digit }
                }
                return index == 16
            }
            if ok { position += 38; return UUID(uuid: raw) }
        }
        return string().flatMap { UUID(uuidString: $0) }
    }

    /// An integer written as digits only (no fraction, no exponent, no leading zero).
    mutating func int() -> Int? {
        skipSpace()
        var negative = false
        if current == UInt8(ascii: "-") { negative = true; position += 1 }
        let start = position
        var value = 0
        while position < bytes.count, (0x30...0x39).contains(bytes[position]) {
            let (times, overflow1) = value.multipliedReportingOverflow(by: 10)
            let (sum, overflow2) = times.addingReportingOverflow(Int(bytes[position] - 0x30))
            guard !overflow1, !overflow2 else { return nil }
            value = sum; position += 1
        }
        let digits = position - start
        guard digits > 0, !(digits > 1 && bytes[start] == 0x30) else { return nil }
        if let next = current, next == UInt8(ascii: ".") || next == UInt8(ascii: "e") || next == UInt8(ascii: "E") { return nil }
        return negative ? -value : value
    }
    /// A finite number as `JSONDecoder` reads a `Double` from the same text.
    mutating func double() -> Double? {
        skipSpace()
        let start = position
        if current == UInt8(ascii: "-") { position += 1 }
        let intStart = position
        while position < bytes.count, (0x30...0x39).contains(bytes[position]) { position += 1 }
        let intDigits = position - intStart
        guard intDigits > 0, !(intDigits > 1 && bytes[intStart] == 0x30) else { return nil }
        if current == UInt8(ascii: ".") {
            position += 1
            let fractionStart = position
            while position < bytes.count, (0x30...0x39).contains(bytes[position]) { position += 1 }
            guard position > fractionStart else { return nil }
        }
        if current == UInt8(ascii: "e") || current == UInt8(ascii: "E") {
            position += 1
            if current == UInt8(ascii: "+") || current == UInt8(ascii: "-") { position += 1 }
            let exponentStart = position
            while position < bytes.count, (0x30...0x39).contains(bytes[position]) { position += 1 }
            guard position > exponentStart else { return nil }
        }
        let token = String(decoding: UnsafeRawBufferPointer(rebasing: bytes[start..<position]), as: UTF8.self)
        guard let value = Double(token), value.isFinite else { return nil }
        return value
    }
    mutating func optionalInt() -> Int?? {
        skipSpace()
        if isNull() { return .some(nil) }
        guard let value = int() else { return nil }
        return .some(value)
    }
    mutating func optionalDouble() -> Double?? {
        skipSpace()
        if isNull() { return .some(nil) }
        guard let value = double() else { return nil }
        return .some(value)
    }
    /// A `Date` as the default `JSONDecoder` reads it: seconds since the reference date.
    mutating func date() -> Date? { double().map { Date(timeIntervalSinceReferenceDate: $0) } }

    /// Passes over one value of any kind (an unknown key's), nested to a sane depth. False where it is not valid JSON.
    mutating func skip(depth: Int = 0) -> Bool {
        skipSpace()
        guard depth < 16, let byte = current else { return false }
        switch byte {
        case UInt8(ascii: "\""): return skipString()
        case UInt8(ascii: "{"):
            return object { _, scanner in scanner.skip(depth: depth + 1) }
        case UInt8(ascii: "["):
            position += 1
            if take(UInt8(ascii: "]")) { return true }
            while true {
                guard skip(depth: depth + 1) else { return false }
                if take(UInt8(ascii: ",")) { continue }
                return take(UInt8(ascii: "]"))
            }
        case UInt8(ascii: "t"): return literal("true")
        case UInt8(ascii: "f"): return literal("false")
        case UInt8(ascii: "n"): return literal("null")
        default: return double() != nil
        }
    }
    /// Passes over a string of any content (escapes included, which `string()` refuses): to the closing quote, `\` taking the byte after it.
    /// False for a raw control byte or a string that does not end.
    private mutating func skipString() -> Bool {
        guard current == UInt8(ascii: "\"") else { return false }
        position += 1
        while position < bytes.count {
            let byte = bytes[position]
            if byte == UInt8(ascii: "\"") { position += 1; return true }
            if byte < 0x20 { return false }
            position += byte == UInt8(ascii: "\\") ? 2 : 1
        }
        return false
    }
    private mutating func literal(_ word: StaticString) -> Bool {
        let count = word.utf8CodeUnitCount
        guard position + count <= bytes.count, memcmp(bytes.baseAddress! + position, word.utf8Start, count) == 0 else { return false }
        position += count; return true
    }
}

extension UnsafeRawBufferPointer {
    /// The bytes are the key `word` (ASCII).
    func isKey(_ word: StaticString) -> Bool {
        count == word.utf8CodeUnitCount && (count == 0 || memcmp(baseAddress!, word.utf8Start, count) == 0)
    }
}

extension FileFingerprint: FastRowDecodable {
    static func fastDecode(_ row: Data) -> Self? {
        row.withUnsafeBytes { raw in var scanner = RowScanner(raw); return scanner.fingerprint().flatMap { scanner.atEnd() ? $0 : nil } }
    }
}
extension RowScanner {
    mutating func fingerprint() -> FileFingerprint? {
        var bytes: Int?, modified: Date?
        guard object({ key, scanner in
            if key.isKey("bytes") { guard bytes == nil else { return false }; bytes = scanner.int(); return bytes != nil }
            if key.isKey("modified") { guard modified == nil else { return false }; modified = scanner.date(); return modified != nil }
            return scanner.skip()
        }), let bytes, let modified else { return nil }
        return FileFingerprint(bytes: bytes, modified: modified)
    }
    mutating func photoMetadata() -> PhotoMetadata? {
        var capturedAt: String??, timezoneOffset: String??, camera: String??, lens: String??, gpsTimestamp: String??
        var width: Int?, height: Int?, orientation: Int?
        var latitude: Double??, longitude: Double??, error: Double??
        guard object({ key, scanner in
            if key.isKey("capturedAt") { guard capturedAt == nil else { return false }; capturedAt = scanner.optionalString(); return capturedAt != nil }
            if key.isKey("timezoneOffset") { guard timezoneOffset == nil else { return false }; timezoneOffset = scanner.optionalString(); return timezoneOffset != nil }
            if key.isKey("camera") { guard camera == nil else { return false }; camera = scanner.optionalString(); return camera != nil }
            if key.isKey("lens") { guard lens == nil else { return false }; lens = scanner.optionalString(); return lens != nil }
            if key.isKey("gpsTimestamp") { guard gpsTimestamp == nil else { return false }; gpsTimestamp = scanner.optionalString(); return gpsTimestamp != nil }
            if key.isKey("width") { guard width == nil else { return false }; width = scanner.int(); return width != nil }
            if key.isKey("height") { guard height == nil else { return false }; height = scanner.int(); return height != nil }
            if key.isKey("orientation") { guard orientation == nil else { return false }; orientation = scanner.int(); return orientation != nil }
            if key.isKey("latitude") { guard latitude == nil else { return false }; latitude = scanner.optionalDouble(); return latitude != nil }
            if key.isKey("longitude") { guard longitude == nil else { return false }; longitude = scanner.optionalDouble(); return longitude != nil }
            if key.isKey("horizontalPositioningErrorMeters") { guard error == nil else { return false }; error = scanner.optionalDouble(); return error != nil }
            return scanner.skip()
        }), let width, let height, let orientation else { return nil }
        return PhotoMetadata(capturedAt: capturedAt ?? nil, timezoneOffset: timezoneOffset ?? nil, camera: camera ?? nil, lens: lens ?? nil,
            width: width, height: height, orientation: orientation, latitude: latitude ?? nil, longitude: longitude ?? nil,
            horizontalPositioningErrorMeters: error ?? nil, gpsTimestamp: gpsTimestamp ?? nil)
    }
}
extension PhotoMetadata: FastRowDecodable {
    static func fastDecode(_ row: Data) -> Self? {
        row.withUnsafeBytes { raw in var scanner = RowScanner(raw); return scanner.photoMetadata().flatMap { scanner.atEnd() ? $0 : nil } }
    }
}
extension PhotoRecord: FastRowDecodable {
    static func fastDecode(_ row: Data) -> Self? {
        row.withUnsafeBytes { raw in
            var scanner = RowScanner(raw)
            var id: UUID?, sourceID: UUID?, path: String?, fingerprint: FileFingerprint?, metadata: PhotoMetadata?
            var issue: String??, digest: String??
            guard scanner.object({ key, scanner in
                if key.isKey("id") { guard id == nil else { return false }; id = scanner.uuid(); return id != nil }
                if key.isKey("sourceID") { guard sourceID == nil else { return false }; sourceID = scanner.uuid(); return sourceID != nil }
                if key.isKey("relativePath") { guard path == nil else { return false }; path = scanner.string(); return path != nil }
                if key.isKey("fingerprint") { guard fingerprint == nil else { return false }; fingerprint = scanner.fingerprint(); return fingerprint != nil }
                if key.isKey("metadata") { guard metadata == nil else { return false }; metadata = scanner.photoMetadata(); return metadata != nil }
                if key.isKey("previewIssue") { guard issue == nil else { return false }; issue = scanner.optionalString(); return issue != nil }
                if key.isKey("contentDigest") { guard digest == nil else { return false }; digest = scanner.optionalString(); return digest != nil }
                return scanner.skip()
            }), scanner.atEnd(), let id, let sourceID, let path, let fingerprint, let metadata else { return nil }
            return PhotoRecord(id: id, sourceID: sourceID, relativePath: path, fingerprint: fingerprint, metadata: metadata,
                previewIssue: issue ?? nil, contentDigest: digest ?? nil)
        }
    }
}
extension PhotoScene: FastRowDecodable {
    static func fastDecode(_ row: Data) -> Self? {
        row.withUnsafeBytes { raw in
            var scanner = RowScanner(raw)
            var photoID: UUID?, setting: String?, model: String?, readAt: Date?
            var input: String??, answer: String??, confidence: Double??, version: Int??
            guard scanner.object({ key, scanner in
                if key.isKey("photoID") { guard photoID == nil else { return false }; photoID = scanner.uuid(); return photoID != nil }
                if key.isKey("setting") { guard setting == nil else { return false }; setting = scanner.string(); return setting != nil }
                if key.isKey("model") { guard model == nil else { return false }; model = scanner.string(); return model != nil }
                if key.isKey("readAt") { guard readAt == nil else { return false }; readAt = scanner.date(); return readAt != nil }
                if key.isKey("input") { guard input == nil else { return false }; input = scanner.optionalString(); return input != nil }
                if key.isKey("answer") { guard answer == nil else { return false }; answer = scanner.optionalString(); return answer != nil }
                if key.isKey("confidence") { guard confidence == nil else { return false }; confidence = scanner.optionalDouble(); return confidence != nil }
                if key.isKey("version") { guard version == nil else { return false }; version = scanner.optionalInt(); return version != nil }
                return scanner.skip()
            }), scanner.atEnd(), let photoID, let setting, let model, let readAt else { return nil }
            return PhotoScene(photoID: photoID, setting: setting, model: model, readAt: readAt, input: input ?? nil, answer: answer ?? nil,
                confidence: confidence ?? nil, version: version ?? nil)
        }
    }
}
