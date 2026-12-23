import Foundation

// Fast readers for a saved trip analysis (`TripAnalysis`): its movements and photo moments are read by
// hand when a row is plain; anything else in the analysis, and any element that is not plain, is decoded
// by `JSONDecoder` from the bytes of that one value, so the result is what `JSONDecoder` gives for the row.

extension RowScanner {
    /// `{"latitude": …, "longitude": …}` as `GeoCoordinate` decodes it (the synthesized decoder does not range-check); nil
    /// for a value outside the range the checked init takes, which `JSONDecoder` then reads.
    mutating func geoCoordinate() -> GeoCoordinate? {
        var latitude: Double?, longitude: Double?
        guard object({ key, scanner in
            if key.isKey("latitude") { guard latitude == nil else { return false }; latitude = scanner.double(); return latitude != nil }
            if key.isKey("longitude") { guard longitude == nil else { return false }; longitude = scanner.double(); return longitude != nil }
            return scanner.skip()
        }), let latitude, let longitude else { return nil }
        return try? GeoCoordinate(latitude: latitude, longitude: longitude)
    }
    /// A raw-value enum written as its string.
    mutating func rawEnum<T: RawRepresentable>(_ type: T.Type) -> T? where T.RawValue == String {
        string().flatMap { T(rawValue: $0) }
    }
    /// One value decoded by `JSONDecoder` from its own bytes (where the fast readers do not cover it). nil where it cannot be read.
    mutating func decoded<T: Decodable>(_ type: T.Type) -> T? {
        guard let raw = rawValue() else { return nil }
        // An empty list needs no decoder (most records of a library hold several: no knowledge, no visits, no routes).
        if raw.count <= 16, let collection = T.self as? any RangeReplaceableCollection.Type, Self.isEmptyList(raw),
           let empty = collection.init() as? T { return empty }
        FastRowFallbacks.note("value:\(String(describing: T.self))")
        return try? JSONDecoder().decode(T.self, from: Data(raw))
    }
    private static func isEmptyList(_ raw: UnsafeRawBufferPointer) -> Bool {
        var open = false
        for byte in raw {
            switch byte {
            case 0x20, 0x0A, 0x0D, 0x09: continue
            case UInt8(ascii: "["): if open { return false }; open = true
            case UInt8(ascii: "]"): return open
            default: return false
            }
        }
        return false
    }
    /// `null` or a value read by `read`. The outer nil is "not that"; the inner nil is a null.
    mutating func optional<T>(_ read: (inout RowScanner) -> T?) -> T?? {
        if null() { return .some(nil) }
        guard let value = read(&self) else { return nil }
        return .some(value)
    }
    /// An element read by `fast`, or else (from the same place) decoded by `JSONDecoder`.
    mutating func element<T: Decodable>(_ type: T.Type, fast: (inout RowScanner) -> T?) -> T? {
        let saved = position
        if let value = fast(&self) { return value }
        rewind(to: saved)
        return decoded(T.self)
    }

    mutating func movementCandidate() -> MovementCandidate? {
        var id: UUID?, sourceID: UUID?, start: Date?, end: Date?, pointIDs: [UUID]?, kind: MovementCandidate.Kind?
        var distance: Double??, modes: [TravelMode]?, method: String?
        guard object({ key, scanner in
            if key.isKey("id") { guard id == nil else { return false }; id = scanner.uuid(); return id != nil }
            if key.isKey("sourceID") { guard sourceID == nil else { return false }; sourceID = scanner.uuid(); return sourceID != nil }
            if key.isKey("start") { guard start == nil else { return false }; start = scanner.date(); return start != nil }
            if key.isKey("end") { guard end == nil else { return false }; end = scanner.date(); return end != nil }
            if key.isKey("pointIDs") { guard pointIDs == nil else { return false }; pointIDs = scanner.array { $0.uuid() }; return pointIDs != nil }
            if key.isKey("kind") { guard kind == nil else { return false }; kind = scanner.rawEnum(MovementCandidate.Kind.self); return kind != nil }
            if key.isKey("minimumDistanceMeters") { guard distance == nil else { return false }; distance = scanner.optionalDouble(); return distance != nil }
            if key.isKey("modeAlternatives") { guard modes == nil else { return false }; modes = scanner.array { $0.rawEnum(TravelMode.self) }; return modes != nil }
            if key.isKey("method") { guard method == nil else { return false }; method = scanner.string(); return method != nil }
            return scanner.skip()
        }), let id, let sourceID, let start, let end, let pointIDs, let kind, let modes, let method else { return nil }
        return MovementCandidate(id: id, sourceID: sourceID, start: start, end: end, pointIDs: pointIDs, kind: kind,
            minimumDistanceMeters: distance ?? nil, modeAlternatives: modes, method: method)
    }

    /// A photo moment with no hand-made anchor (`manualAnchor` absent or null); one with an anchor is left to `JSONDecoder`.
    mutating func tripPhotoMoment() -> TripPhotoMoment? {
        var photoID: UUID?, time: Date??, coordinate: GeoCoordinate??, basis: TripPhotoMoment.LocationBasis?
        var clock: UUID??, location: UUID??
        guard object({ key, scanner in
            if key.isKey("photoID") { guard photoID == nil else { return false }; photoID = scanner.uuid(); return photoID != nil }
            if key.isKey("time") { guard time == nil else { return false }; time = scanner.optional { $0.date() }; return time != nil }
            if key.isKey("coordinate") { guard coordinate == nil else { return false }; coordinate = scanner.optional { $0.geoCoordinate() }; return coordinate != nil }
            if key.isKey("locationBasis") { guard basis == nil else { return false }; basis = scanner.rawEnum(TripPhotoMoment.LocationBasis.self); return basis != nil }
            if key.isKey("clockRevisionID") { guard clock == nil else { return false }; clock = scanner.optional { $0.uuid() }; return clock != nil }
            if key.isKey("locationRevisionID") { guard location == nil else { return false }; location = scanner.optional { $0.uuid() }; return location != nil }
            if key.isKey("manualAnchor") { return scanner.null() }
            return scanner.skip()
        }), let photoID, let basis else { return nil }
        return TripPhotoMoment(photoID: photoID, time: time ?? nil, coordinate: coordinate ?? nil, locationBasis: basis,
            clockRevisionID: clock ?? nil, locationRevisionID: location ?? nil)
    }
}

extension MovementCandidate: FastRowDecodable {
    static func fastDecode(_ row: Data) -> Self? {
        row.withUnsafeBytes { raw in var scanner = RowScanner(raw); return scanner.movementCandidate().flatMap { scanner.atEnd() ? $0 : nil } }
    }
}
extension TripPhotoMoment: FastRowDecodable {
    static func fastDecode(_ row: Data) -> Self? {
        row.withUnsafeBytes { raw in var scanner = RowScanner(raw); return scanner.tripPhotoMoment().flatMap { scanner.atEnd() ? $0 : nil } }
    }
}

extension TripAnalysis: FastRowDecodable {
    static func fastDecode(_ row: Data) -> Self? {
        row.withUnsafeBytes { raw in
            var scanner = RowScanner(raw)
            var id: UUID?, revision: UUID?, signature: String?, generatedAt: Date?, algorithm: String?
            var visits: [VisitCandidate]?, movements: [MovementCandidate]?, photos: [TripPhotoMoment]?, warnings: [String]?
            var observationIDs: [UUID]??, intervals: [SemanticInterval]??, waypoints: [CoincidentPhotoWaypoint]??
            var pairs: [ReviewedShutterPair]??, ruleVersion: Int??
            guard scanner.object({ key, scanner in
                if key.isKey("id") { guard id == nil else { return false }; id = scanner.uuid(); return id != nil }
                if key.isKey("tripRevisionID") { guard revision == nil else { return false }; revision = scanner.uuid(); return revision != nil }
                if key.isKey("inputSignature") { guard signature == nil else { return false }; signature = scanner.string(); return signature != nil }
                if key.isKey("generatedAt") { guard generatedAt == nil else { return false }; generatedAt = scanner.date(); return generatedAt != nil }
                if key.isKey("algorithm") { guard algorithm == nil else { return false }; algorithm = scanner.string(); return algorithm != nil }
                if key.isKey("visits") { guard visits == nil else { return false }; visits = scanner.decoded([VisitCandidate].self); return visits != nil }
                if key.isKey("movements") {
                    guard movements == nil else { return false }
                    movements = scanner.array { $0.element(MovementCandidate.self) { $0.movementCandidate() } }; return movements != nil
                }
                if key.isKey("photos") {
                    guard photos == nil else { return false }
                    photos = scanner.array { $0.element(TripPhotoMoment.self) { $0.tripPhotoMoment() } }; return photos != nil
                }
                if key.isKey("warnings") { guard warnings == nil else { return false }; warnings = scanner.array { $0.string() }; return warnings != nil }
                if key.isKey("observationIDs") { guard observationIDs == nil else { return false }; observationIDs = scanner.optional { $0.array { $0.uuid() } }; return observationIDs != nil }
                if key.isKey("providerIntervals") { guard intervals == nil else { return false }; intervals = scanner.optional { $0.decoded([SemanticInterval].self) }; return intervals != nil }
                if key.isKey("coincidentPhotoWaypoints") { guard waypoints == nil else { return false }; waypoints = scanner.optional { $0.decoded([CoincidentPhotoWaypoint].self) }; return waypoints != nil }
                if key.isKey("reviewedShutterPairs") { guard pairs == nil else { return false }; pairs = scanner.optional { $0.decoded([ReviewedShutterPair].self) }; return pairs != nil }
                if key.isKey("ruleVersion") { guard ruleVersion == nil else { return false }; ruleVersion = scanner.optionalInt(); return ruleVersion != nil }
                return scanner.skip()
            }), scanner.atEnd(), let id, let revision, let signature, let generatedAt, let algorithm,
                let visits, let movements, let photos, let warnings else { return nil }
            return TripAnalysis(id: id, tripRevisionID: revision, inputSignature: signature, generatedAt: generatedAt, algorithm: algorithm,
                visits: visits, movements: movements, photos: photos, warnings: warnings, observationIDs: observationIDs ?? nil,
                providerIntervals: intervals ?? nil, coincidentPhotoWaypoints: waypoints ?? nil, reviewedShutterPairs: pairs ?? nil,
                ruleVersion: ruleVersion ?? nil)
        }
    }
}
