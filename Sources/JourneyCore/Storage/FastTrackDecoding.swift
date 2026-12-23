import Foundation

/// A reader for the one shape that fills most stored rows, an array of `TrackObservation`s, as `JSONEncoder` writes it.
/// `JSONDecoder` spends its time on the many small keyed containers of such rows and does not get faster on more threads;
/// this reads the bytes directly. Anything it does not recognise (an unknown key, a `\u` escape, a raw control character, a
/// value of another type, a coordinate `GeoCoordinate.init` refuses) returns nil and the caller decodes with `JSONDecoder`
/// as before, so a row reads to the same values either way.
struct FastJSONReader {
    let bytes: UnsafeBufferPointer<UInt8>
    var position = 0
    init(_ bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

    mutating func skipSpace() {
        while position < bytes.count, bytes[position] == 0x20 || bytes[position] == 0x0A || bytes[position] == 0x09 || bytes[position] == 0x0D { position += 1 }
    }
    mutating func eat(_ byte: UInt8) -> Bool {
        skipSpace()
        if position < bytes.count, bytes[position] == byte { position += 1; return true }
        return false
    }
    /// The text of a string, with `\" \\ \/ \n \t \r \b \f` undone; nil for `\u`, a raw control character or an unfinished string.
    mutating func string() -> String? {
        skipSpace()
        guard position < bytes.count, bytes[position] == 0x22 else { return nil }
        let start = position + 1
        var end = start, plain = true
        while end < bytes.count, bytes[end] != 0x22 {
            let byte = bytes[end]
            if byte < 0x20 { return nil }
            if byte == 0x5C { plain = false; end += 2 } else { end += 1 }
        }
        guard end < bytes.count else { return nil }
        position = end + 1
        if plain { return String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<end]), as: UTF8.self) }
        var out = [UInt8]()
        out.reserveCapacity(end - start)
        var at = start
        while at < end {
            let byte = bytes[at]
            if byte != 0x5C { out.append(byte); at += 1; continue }
            switch bytes[at + 1] {
            case 0x22: out.append(0x22)
            case 0x5C: out.append(0x5C)
            case 0x2F: out.append(0x2F)
            case 0x6E: out.append(0x0A)
            case 0x74: out.append(0x09)
            case 0x72: out.append(0x0D)
            case 0x62: out.append(0x08)
            case 0x66: out.append(0x0C)
            default: return nil
            }
            at += 2
        }
        return String(decoding: out, as: UTF8.self)
    }
    mutating func number() -> Double? {
        skipSpace()
        let start = position
        while position < bytes.count {
            let byte = bytes[position]
            if (byte >= 0x30 && byte <= 0x39) || byte == 0x2E || byte == 0x2D || byte == 0x2B || byte == 0x65 || byte == 0x45 { position += 1 } else { break }
        }
        let length = position - start
        guard length > 0, length < 40 else { return nil }
        // The standard library's own text-to-Double (what `JSONDecoder` uses), which also refuses "1." and ".5".
        return Double(String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<position]), as: UTF8.self))
    }
    mutating func uuid() -> UUID? { string().flatMap { UUID(uuidString: $0) } }

    mutating func coordinate() -> GeoCoordinate? {
        guard eat(0x7B) else { return nil }
        var latitude: Double?, longitude: Double?
        while true {
            guard let key = string(), eat(0x3A), let value = number() else { return nil }
            if key == "latitude" { latitude = value } else if key == "longitude" { longitude = value } else { return nil }
            if eat(0x2C) { continue }
            guard eat(0x7D) else { return nil }
            break
        }
        guard let latitude, let longitude else { return nil }
        return try? GeoCoordinate(latitude: latitude, longitude: longitude)
    }

    mutating func observation() -> TrackObservation? {
        guard eat(0x7B) else { return nil }
        var id: UUID?, sourceID: UUID?, segment: String?, time: Double?, coordinate: GeoCoordinate?
        var accuracy: Double?, origin: TrackObservation.Origin?, path: String?
        while true {
            guard let key = string(), eat(0x3A) else { return nil }
            switch key {
            case "id": id = uuid(); if id == nil { return nil }
            case "sourceID": sourceID = uuid(); if sourceID == nil { return nil }
            case "segmentID": segment = string(); if segment == nil { return nil }
            case "timestamp": time = number(); if time == nil { return nil }
            case "coordinate": coordinate = self.coordinate(); if coordinate == nil { return nil }
            case "accuracyMeters": accuracy = number(); if accuracy == nil { return nil }
            case "origin": origin = string().flatMap { TrackObservation.Origin(rawValue: $0) }; if origin == nil { return nil }
            case "sourcePath": path = string(); if path == nil { return nil }
            default: return nil
            }
            if eat(0x2C) { continue }
            guard eat(0x7D) else { return nil }
            break
        }
        guard let id, let sourceID, let segment, let time, let coordinate, let origin, let path else { return nil }
        return TrackObservation(sourceID: sourceID, segmentID: segment, timestamp: Date(timeIntervalSinceReferenceDate: time),
                                coordinate: coordinate, accuracyMeters: accuracy, origin: origin, sourcePath: path, id: id)
    }

    /// `[observation, ...]`, positioned at its opening bracket.
    mutating func observations() -> [TrackObservation]? {
        guard eat(0x5B) else { return nil }
        var found: [TrackObservation] = []
        if eat(0x5D) { return found }
        while true {
            guard let one = observation() else { return nil }
            found.append(one)
            if eat(0x2C) { continue }
            guard eat(0x5D) else { return nil }
            return found
        }
    }

    /// Steps over one value of any kind (for a key this reader does not read).
    mutating func skipValue() -> Bool {
        skipSpace()
        guard position < bytes.count else { return false }
        switch bytes[position] {
        case 0x22:
            position += 1
            while position < bytes.count, bytes[position] != 0x22 { position += bytes[position] == 0x5C ? 2 : 1 }
            guard position < bytes.count else { return false }
            position += 1
            return true
        case 0x7B, 0x5B:
            var depth = 0
            while position < bytes.count {
                let byte = bytes[position]
                if byte == 0x22 { guard skipValue() else { return false }; continue }
                if byte == 0x7B || byte == 0x5B { depth += 1 } else if byte == 0x7D || byte == 0x5D { depth -= 1 }
                position += 1
                if depth == 0 { return true }
            }
            return false
        default:
            while position < bytes.count, ![0x2C, 0x7D, 0x5D, 0x20, 0x0A, 0x09, 0x0D].contains(bytes[position]) { position += 1 }
            return true
        }
    }

    /// The `TrackObservation` array under `key` of a JSON object, wherever the key stands among the others.
    static func observations(forKey wanted: String, in data: Data) -> [TrackObservation]? {
        data.withUnsafeBytes { raw -> [TrackObservation]? in
            var reader = FastJSONReader(raw.bindMemory(to: UInt8.self))
            guard reader.eat(0x7B) else { return nil }
            var found: [TrackObservation]?
            while true {
                guard let key = reader.string(), reader.eat(0x3A) else { return nil }
                if key == wanted, found == nil { found = reader.observations(); if found == nil { return nil } }
                else if !reader.skipValue() { return nil }
                if reader.eat(0x2C) { continue }
                guard reader.eat(0x7D) else { return nil }
                return found
            }
        }
    }

    static func observation(from data: Data) -> TrackObservation? {
        data.withUnsafeBytes { raw -> TrackObservation? in
            var reader = FastJSONReader(raw.bindMemory(to: UInt8.self))
            guard let one = reader.observation() else { return nil }
            reader.skipSpace()
            return reader.position == reader.bytes.count ? one : nil
        }
    }
}

extension TrackObservation: FastRowDecodable {
    static func fastDecode(_ row: Data) -> TrackObservation? { FastJSONReader.observation(from: row) }
}
