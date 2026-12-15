import Foundation

/// Composite photo anchors keep one chronological chain without reclassifying human pins as GPS.
enum PhotoLocationEvidence {
    private struct Entry: Codable {
        let photoID: UUID
        let sourceFolderID: UUID
        let relativePath: String
        let originalContentDigest: String?
        let metadata: PhotoMetadata
        let clock: ClockRevision?
        let location: PhotoLocationRevision?
        let time: Date
        let coordinate: GeoCoordinate
        let origin: TrackObservation.Origin
        let geotagProof: PhotoGeotagRouteEvidence.Proof?
        /// The owner confirmed the app's estimate for this photo: it is placed there as a decided
        /// place, not a GPS reading and not a pin. Absent otherwise, so older bundles keep their bytes.
        var confirmedEstimate: Bool? = nil
        /// The app moved this set-aside reading on its own, by this rule and these readings: an
        /// inferred position, not a GPS reading and not the owner's. Absent otherwise.
        var automaticCorrection: PhotoFixFusion.Correction? = nil
        /// A rough reading the route passes through (`PhotoFixFusion.standingRough`); see `PhotoGPSEvidence`.
        var standingRough: Bool? = nil
    }
    private struct Bundle: Codable { let version: Int; let entries: [Entry] }
    static func make(trip: TravelTrip, photos: [PhotoRecord], temporal: TemporalSnapshot, includeReviewedEstimates: Bool = false,
        decisions: PhotoPlacementDecisions = .init()) throws -> ImportedEvidence? {
        let members = Set(trip.photoIDs)
        let sources = includeReviewedEstimates ? Dictionary(uniqueKeysWithValues:temporal.sources.map { ($0.id,$0) }) : [:]
        let points = includeReviewedEstimates ? Dictionary(uniqueKeysWithValues:temporal.points.map { ($0.id,$0) }) : [:]
        var entries: [Entry] = [], hasHumanPin = false, hasReviewed = false
        var unlocated: [(photo: PhotoRecord, location: PhotoLocationRevision?, time: Date)] = []
        // A place the app worked out between the photo's neighbours and the owner accepted after a time
        // change (`ManualPhotoAnchor.estimated`) is shown on the maps but is no route evidence, as a wide
        // automatic estimate is not: it says only what its neighbours say, and the route runs between them.
        // Nor does the photo's own GPS, which the accepted estimate replaced (`PhotoGPSEvidence` leaves it out too).
        let estimated = Set(photos.filter { members.contains($0.id) && temporal.routingLocationRevision(for: $0.id)?.manualAnchor?.isEstimate == true }.map(\.id))
        // Nor does a photo in the 임시 보관함 (`PhotoGPSEvidence` leaves it out too).
        // Each photo is read on its own, in parts side by side; the outcomes are taken in photo order, and
        // the error thrown is the first photo's in order, as one pass over the photos gives.
        enum Outcome { case skipped, unlocated(PhotoRecord, PhotoLocationRevision?, Date), entry(Entry, pin: Bool, proof: Bool) }
        let chosen = photos.filter { members.contains($0.id) && !estimated.contains($0.id) && !decisions.held.contains($0.id) }
        let outcomes = try ParallelWork.orderedMap(Database.decodingParts(chosen.count, perPart: 8)) { range in try chosen[range].map { photo -> Outcome in
            let location = temporal.routingLocationRevision(for: photo.id)
            guard let time = try CameraClock.resolve(photo.metadata, parameters: temporal.clockParameters(for: photo.id)).corrected else {
                if includeReviewedEstimates, location?.estimate != nil { throw PhotoGeotagRouteEvidence.CorrectionError.staleClock }
                return .skipped
            }
            guard time >= trip.start, time <= trip.end else { return .skipped }
            let pin = location?.manualAnchor?.coordinate
            let stale = location?.manualAnchor == nil && location?.estimate != nil &&
                location?.clockRevisionID != temporal.clockRevision(for: photo.id)?.id
            if includeReviewedEstimates, location?.estimate != nil,
               stale || location?.correctedTime != time {
                throw PhotoGeotagRouteEvidence.CorrectionError.staleClock
            }
            let estimate = includeReviewedEstimates && !stale ? location?.estimate : nil
            let embedded = photo.metadata.latitude.flatMap { lat in photo.metadata.longitude.flatMap { try? GeoCoordinate(latitude: lat, longitude: $0) } }
            guard let coordinate = pin ?? estimate?.coordinate ?? embedded else {
                return decisions.confirmed.contains(photo.id) ? .unlocated(photo, location, time) : .skipped
            }
            var proof:PhotoGeotagRouteEvidence.Proof?
            if pin == nil, let estimate, let location {
                guard let source = sources[estimate.sourceID] else { throw LibraryError.temporal(String(localized: "검토한 위치 제안의 원시 출처가 없습니다. 위치 제안을 다시 검토하세요.")) }
                proof = try PhotoGeotagRouteEvidence.prepare(revision:location,time:time,clockRevisionID:temporal.clockRevision(for:photo.id)?.id,
                    source:source,points:estimate.evidencePointIDs.compactMap { points[$0] })
            }
            return .entry(Entry(photoID: photo.id, sourceFolderID: photo.sourceID, relativePath: photo.relativePath,
                originalContentDigest: photo.contentDigest ?? location?.manualAnchor?.aiExplanation?.originalSHA256, metadata: photo.metadata, clock: temporal.clockRevision(for: photo.id),
                location: location, time: time, coordinate: coordinate, origin: pin != nil ? .humanPhotoPlace : (proof != nil ? .reviewedPhotoLocation : .photoGPS),geotagProof:proof),
                pin: pin != nil, proof: proof != nil)
        } }
        for outcome in outcomes.joined() {
            switch outcome {
            case .skipped: break
            case .unlocated(let photo, let location, let time): unlocated.append((photo, location, time))
            case .entry(let entry, let pin, let proof):
                hasHumanPin = hasHumanPin || pin
                hasReviewed = hasReviewed || proof
                entries.append(entry)
            }
        }
        // Read the recorded positions together, as the plain photo bundle does: a set-aside reading
        // does not shape the route unless the owner trusts it, and a confirmed estimate takes its place.
        // A confirmed photo without a position of its own is placed where the readings around it say.
        var fixes: [PhotoFixFusion.Fix] = entries.filter { $0.origin == .photoGPS }.map {
            .init(id: $0.photoID, time: $0.time, coordinate: $0.coordinate, camera: $0.metadata.camera ?? "",
                accuracyMeters: $0.metadata.horizontalPositioningErrorMeters)
        }
        // As the plain photo bundle does: a photo taken where the traveller was not is no place on the journey.
        // A reading set aside below is judged where the app places it, not where it was recorded.
        // Every rule reads the readings once for all the questions asked of them (`PhotoFixFusion.Reading`).
        var fusion = PhotoFixFusion.Reading(fixes)
        let elsewhere = fusion.elsewhere(trusted: decisions.trusted, confirmed: decisions.confirmed)
        if !elsewhere.isEmpty {
            entries.removeAll { $0.origin == .photoGPS && elsewhere.contains($0.photoID) }
            fixes.removeAll { elsewhere.contains($0.id) }
            fusion = PhotoFixFusion.Reading(fixes)
        }
        var aside = fusion.setAside.subtracting(decisions.trusted)
        let corrections = aside.isEmpty ? [:] : fusion.explainedEstimates
        // As in `PhotoGPSEvidence`: a rough reading the route passes through keeps its place on it.
        let standing = fusion.standingRough(corrected: Set(corrections.keys))
        aside.subtract(standing)
        var confirmed = corrections.filter { decisions.confirmed.contains($0.key) && aside.contains($0.key) }.mapValues(\.coordinate)
        if !unlocated.isEmpty {
            let placed = PhotoFixFusion.timeEstimates(unlocated: unlocated.map { ($0.photo.id, $0.time) },
                trusted: fixes.filter { !aside.contains($0.id) && !standing.contains($0.id) })
            confirmed.merge(placed) { kept, _ in kept }
        }
        let confirmedUnlocated = unlocated.filter { confirmed[$0.photo.id] != nil }
        // Keep legacy metadata bytes and identities exact when there are no actual pin overrides.
        guard hasHumanPin || hasReviewed || !confirmedUnlocated.isEmpty else { return try PhotoGPSEvidence.make(trip: trip, photos: photos, temporal: temporal, decisions: decisions) }
        func decided(_ photo: PhotoRecord, _ location: PhotoLocationRevision?, _ time: Date, _ coordinate: GeoCoordinate) -> Entry {
            Entry(photoID: photo.id, sourceFolderID: photo.sourceID, relativePath: photo.relativePath,
                originalContentDigest: photo.contentDigest ?? location?.manualAnchor?.aiExplanation?.originalSHA256, metadata: photo.metadata,
                clock: temporal.clockRevision(for: photo.id), location: location, time: time, coordinate: coordinate,
                origin: .humanPhotoPlace, geotagProof: nil, confirmedEstimate: true)
        }
        let records = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        entries = entries.compactMap { entry in
            guard entry.origin == .photoGPS, aside.contains(entry.photoID) else { return entry }
            if let estimate = confirmed[entry.photoID], let photo = records[entry.photoID] { return decided(photo, entry.location, entry.time, estimate) }
            // Not decided by the owner: the app's own correction, when the other readings place it.
            guard let correction = corrections[entry.photoID], PhotoFixFusion.anchorsRoutes(correction) else { return nil }
            return Entry(photoID: entry.photoID, sourceFolderID: entry.sourceFolderID, relativePath: entry.relativePath,
                originalContentDigest: entry.originalContentDigest, metadata: entry.metadata, clock: entry.clock, location: entry.location,
                time: entry.time, coordinate: correction.coordinate, origin: .automaticPhotoPlace, geotagProof: nil, automaticCorrection: correction)
        }
        for index in entries.indices where entries[index].origin == .photoGPS && standing.contains(entries[index].photoID) { entries[index].standingRough = true }
        entries += confirmedUnlocated.compactMap { item in confirmed[item.photo.id].map { decided(item.photo, item.location, item.time, $0) } }
        hasHumanPin = hasHumanPin || entries.contains { $0.confirmedEstimate == true }
        guard !entries.isEmpty else { return nil }
        guard entries.count <= 100_000 else { throw LibraryError.temporal(String(localized: "사진 위치 근거는100,000장까지 정리할 수 있습니다.")) }
        return try parse(encode(Bundle(version: hasReviewed ? 2 : 1, entries: entries.sorted { $0.photoID.uuidString < $1.photoID.uuidString })))
    }
    static func parse(_ bytes: Data, sourceID: UUID? = nil) throws -> ImportedEvidence {
        guard !bytes.isEmpty, bytes.count <= 64 * 1024 * 1024 else { throw LibraryError.temporal(String(localized: "사진 위치 근거 묶음의 크기를 확인할 수 없습니다.")) }
        let bundle = try decodeBundle(bytes)
        guard [1,2].contains(bundle.version), (1...100_000).contains(bundle.entries.count),
              Set(bundle.entries.map(\.photoID)).count == bundle.entries.count,
              bundle.entries.map(\.photoID) == bundle.entries.map(\.photoID).sorted(by: { $0.uuidString < $1.uuidString }),
              (bundle.version == 1 ? bundle.entries.contains(where:{ $0.origin == .humanPhotoPlace }) && !bundle.entries.contains(where:{ $0.origin == .reviewedPhotoLocation }) : bundle.entries.contains(where:{ $0.origin == .reviewedPhotoLocation })), try encode(bundle) == bytes else {
            throw LibraryError.temporal(String(localized: "사진 위치 근거의 버전·구성·원문이 일치하지 않습니다."))
        }
        let digest = FileDigest.sha256(bytes)
        let prefix = "journey-photo-locations-v\(bundle.version)"
        let id = try PhotoEvidenceIdentifier.make("\(prefix):source:\(digest)")
        guard sourceID == nil || sourceID == id else { throw LibraryError.temporal(String(localized: "사진 위치 근거 ID와 원문이 일치하지 않습니다.")) }
        // Each entry is checked on its own, in parts side by side; the points keep entry order, and the
        // error thrown is the first entry's in order, as one pass over the entries gives.
        let entries = bundle.entries
        let points = try ParallelWork.orderedMap(Database.decodingParts(entries.count, perPart: 32)) { range in try entries[range].map { entry -> TrackObservation in
            guard !entry.relativePath.isEmpty, entry.relativePath.utf8.count <= 8192,
                  entry.clock == nil || entry.clock?.photoID == entry.photoID,
                  entry.location == nil || entry.location?.photoID == entry.photoID,
                  (entry.origin == .reviewedPhotoLocation) == (entry.geotagProof != nil),
                  entry.time.timeIntervalSince1970.isFinite,
                  try CameraClock.resolve(entry.metadata, parameters: entry.clock?.parameters).corrected == entry.time else {
                throw LibraryError.temporal(String(localized: "사진의 보관된 시각·위치 수정 근거가 일치하지 않습니다."))
            }
            _ = try GeoCoordinate(latitude: entry.coordinate.latitude, longitude: entry.coordinate.longitude)
            if let content = entry.originalContentDigest {
                guard content.count == 64, content.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                    throw LibraryError.temporal(String(localized: "사진 원본의 보관된 해시 형식을 확인할 수 없습니다."))
                }
            }
            let radius: Double?
            switch entry.origin {
            case .photoGPS:
                guard let latitude = entry.metadata.latitude, let longitude = entry.metadata.longitude,
                      try GeoCoordinate(latitude: latitude, longitude: longitude) == entry.coordinate,
                      bundle.version == 1 || entry.location?.estimate == nil || entry.location?.clockRevisionID != entry.clock?.id,
                      entry.location?.manualAnchor?.coordinate == nil else { throw LibraryError.temporal(String(localized: "EXIF 위치와 사진 근거가 일치하지 않습니다.")) }
                guard entry.metadata.hasValidHorizontalError else { throw LibraryError.temporal(String(localized: "보관된 사진 GPS의 수평 오차를 확인할 수 없습니다.")) }
                guard entry.standingRough != true || (entry.metadata.horizontalPositioningErrorMeters ?? 0) <= PhotoFixFusion.roughestMeters else {
                    throw LibraryError.temporal(String(localized: "동선에 포함한 사진 위치의 오차가 한도를 넘습니다."))
                }
                radius = entry.metadata.horizontalPositioningErrorMeters
            case .humanPhotoPlace where entry.confirmedEstimate == true:
                // An estimate the owner confirmed: never a GPS reading or a coordinate pin of its own.
                guard entry.geotagProof == nil, entry.location?.manualAnchor?.coordinate == nil else {
                    throw LibraryError.temporal(String(localized: "확정한 사진 위치와 보관된 사진이 일치하지 않습니다. 사진을 다시 검토하세요."))
                }
                radius = nil
            case .automaticPhotoPlace:
                guard entry.geotagProof == nil, entry.confirmedEstimate == nil, entry.location?.manualAnchor?.coordinate == nil,
                      let correction = entry.automaticCorrection, correction.coordinate == entry.coordinate, !correction.witnessIDs.isEmpty else {
                    throw LibraryError.temporal(String(localized: "자동 보정한 사진 위치의 근거를 확인할 수 없습니다."))
                }
                // The estimate's own radius: a wide one breaks the route into an unconfirmed gap.
                radius = correction.radiusMeters
            case .humanPhotoPlace:
                guard entry.confirmedEstimate == nil, let anchor = entry.location?.manualAnchor, anchor.coordinate == entry.coordinate,
                      anchor.originalSHA256 == nil || anchor.originalSHA256 == entry.originalContentDigest,
                      anchor.aiExplanation == nil || anchor.aiExplanation?.photoID == entry.photoID else {
                    throw LibraryError.temporal(String(localized: "직접 연결한 장소와 보관된 사진이 일치하지 않습니다. 사진을 다시 검토하세요."))
                }
                radius = anchor.radiusMeters
            case .reviewedPhotoLocation:
                guard bundle.version == 2, let location = entry.location, let estimate = location.estimate,
                      estimate.coordinate == entry.coordinate, let proof = entry.geotagProof else { throw LibraryError.temporal(String(localized: "검토한 위치 제안의 좌표·근거가 일치하지 않습니다.")) }
                try PhotoGeotagRouteEvidence.validate(proof,revision:location,time:entry.time,clockRevisionID:entry.clock?.id)
                radius = estimate.radiusMeters
            default: throw LibraryError.temporal(String(localized: "지원하지 않는 사진 위치 근거 종류입니다."))
            }
            let camera = entry.metadata.camera.flatMap { $0.isEmpty ? nil : $0 } ?? entry.photoID.uuidString
            return TrackObservation(sourceID: id, segmentID: "photo:\(entry.sourceFolderID):\(camera)",
                timestamp: entry.time, coordinate: entry.coordinate, accuracyMeters: radius, origin: entry.origin,
                sourcePath: "photos/\(entry.photoID)/\(entry.origin == .reviewedPhotoLocation ? "reviewedLocation" : (entry.origin == .humanPhotoPlace ? "humanPlace" : (entry.origin == .automaticPhotoPlace ? "automaticPlace" : (entry.standingRough == true ? TrackObservation.standingRoughPathName : "embeddedGPS"))))",
                id: try PhotoEvidenceIdentifier.make("\(prefix):point:\(digest):\(entry.photoID)"))
        } }.flatMap { $0 }
        return ImportedEvidence(source: EvidenceSource(id: id, title: bundle.version == 2 ? String(localized: "사진 GPS와 검토한 보정 위치 · \(String(describing: points.count))장") : String(localized: "사진 촬영 위치와 직접 연결한 장소 · \(String(describing: points.count))장"), kind: .photoLocations,
            contentDigest: digest, importedAt: Date(), pointCount: points.count,
            warnings: ["원본 EXIF 위치와 직접 연결한 장소 핀을 구분합니다. 직접 연결한 장소는 사용자 기록이며 GPS 측정·실제 방문·이동의 증명이 아닙니다.",
                       "사진 사이 경로는 도로망 후보로만 계산하며 연속 GPS 트랙·관찰한 항공 경로로 사용하지 않습니다."] + (bundle.version == 2 ? ["검토한 사진 위치 추정에는 원시 자료·지점과 계산 조건을 보관합니다. 사진의 센서 GPS나 실제 촬영 위치의 확정으로 바꾸지 않습니다."] : [])),
            points: points.sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp }, rawData: bytes, intervals: [])
    }
    static func aiReferences(in bytes: Data) throws -> [AIPhotoPlaceReference] {
        try decodeBundle(bytes).entries.compactMap { $0.location?.manualAnchor?.aiExplanation }
    }
    static func automaticCorrections(in bytes: Data) throws -> [AutomaticPhotoCorrection] {
        try decodeBundle(bytes).entries.compactMap { entry in
            guard let correction = entry.automaticCorrection, let latitude = entry.metadata.latitude, let longitude = entry.metadata.longitude,
                  let recorded = try? GeoCoordinate(latitude: latitude, longitude: longitude) else { return nil }
            return .init(photoID: entry.photoID, time: entry.time, recorded: recorded, correction: correction)
        }
    }
    static func includesReviewedEstimates(in bytes:Data) throws -> Bool { try decodeBundle(bytes).version == 2 }
    static func geotagProofs(in bytes:Data) throws -> [PhotoGeotagRouteEvidence.Proof] {
        try decodeBundle(bytes).entries.compactMap(\.geotagProof)
    }
    static func mapPlaceReferences(in bytes:Data) throws -> [PhotoMapPlaceReference] {
        try decodeBundle(bytes).entries.compactMap { $0.location?.manualAnchor?.mapPlace }
    }
    /// The bundle the bytes hold. Bytes as `encode` writes them are decoded a part of the list at a time
    /// side by side; anything else, or any part that does not decode, is decoded whole as before.
    /// The AI, geotag and map references of one bundle, decoded once.
    static func references(in bytes: Data) throws -> (ai: [AIPhotoPlaceReference], geotag: [PhotoGeotagRouteEvidence.Proof], map: [PhotoMapPlaceReference]) {
        let entries = try decodeBundle(bytes).entries
        return (entries.compactMap { $0.location?.manualAnchor?.aiExplanation }, entries.compactMap(\.geotagProof),
                entries.compactMap { $0.location?.manualAnchor?.mapPlace })
    }
    /// The last large bundle decoded and its bytes: one analysis reads the same bytes several times (to
    /// check them, for their references, and to compare a bundle made again), and decoding is a function
    /// of the bytes alone.
    private static let lastDecoded = LastDecoded()
    private final class LastDecoded: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: (bytes: Data, bundle: Bundle)?
        func bundle(for bytes: Data) -> Bundle? { lock.withLock { kept.flatMap { $0.bytes == bytes ? $0.bundle : nil } } }
        func keep(_ bundle: Bundle, for bytes: Data) { lock.withLock { kept = (bytes, bundle) } }
    }
    private static func decodeBundle(_ bytes: Data) throws -> Bundle {
        guard bytes.count >= 1 << 16 else { return try decodeBundleAgain(bytes) }
        if let kept = lastDecoded.bundle(for: bytes) {
            if RoutingTuning.verifies {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                let held = try encoder.encode(kept), fresh = try encoder.encode(decodeBundleAgain(bytes))
                precondition(held == fresh, "a kept photo evidence bundle differs from its bytes")
            }
            return kept
        }
        let bundle = try decodeBundleAgain(bytes)
        lastDecoded.keep(bundle, for: bytes)
        return bundle
    }
    private static func decodeBundleAgain(_ bytes: Data) throws -> Bundle {
        func whole() throws -> Bundle { try JSONDecoder().decode(Bundle.self, from: bytes) }
        guard let (entries, version) = EvidenceBundleParts.decode(bytes, as: Entry.self) else { return try whole() }
        let bundle = Bundle(version: version, entries: entries)
        if RoutingTuning.verifies {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let parted = try encoder.encode(bundle), single = try encoder.encode(whole())
            precondition(parted == single, "photo evidence decoded in parts differs")
        }
        return bundle
    }

    /// The bundle's bytes, as one encoder writes them. A long list is encoded a part at a time side by
    /// side (`EvidenceBundleParts`).
    private static func encode(_ bundle: Bundle) throws -> Data {
        try EvidenceBundleParts.encode(bundle.entries, version: bundle.version) {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return try encoder.encode(bundle)
        }
    }
}

/// A photo evidence bundle, `{"entries":[…],"version":n}` as one encoder writes it (keys sorted, no
/// spaces), encoded and decoded a part of its list at a time side by side (`PhotoLocationEvidence`,
/// `PhotoGPSEvidence`).
enum EvidenceBundleParts {
    /// The bundle of `entries` and `version`: a long list encoded in parts and joined the way the encoder
    /// joins it, else `whole()`. The self-check encodes it whole as well and compares.
    static func encode<Entry: Encodable>(_ entries: [Entry], version: Int, width: Int = RoutingTuning.workers,
                                         whole: () throws -> Data) throws -> Data {
        func encoder() -> JSONEncoder { let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return encoder }
        let parts = Database.decodingParts(entries.count, perPart: 64)
        guard parts.count > 1 else { return try whole() }
        let encoded = try ParallelWork.orderedMap(parts, width: width) { range in try encoder().encode(Array(entries[range])) }
        var data = Data("{\"entries\":[".utf8)
        for (index, part) in encoded.enumerated() {
            guard part.first == UInt8(ascii: "["), part.last == UInt8(ascii: "]"), part.count > 2 else { return try whole() }
            if index > 0 { data.append(UInt8(ascii: ",")) }
            data.append(part.dropFirst().dropLast())
        }
        data.append(contentsOf: "],\"version\":\(version)}".utf8)
        if RoutingTuning.verifies { let all = try whole(); precondition(data == all, "photo evidence encoded in parts differs") }
        return data
    }

    /// The entries and version of large bytes as `encode` writes them, decoded in parts side by side; nil
    /// for small bytes, any other shape, any part that does not decode to one entry for each of its
    /// spans, or `width` 1: decode them whole. Only bytes one decoder reading them whole would accept are
    /// read in parts, so anything it refuses is refused by it, with its error.
    static func decode<Entry: Decodable>(_ bytes: Data, as type: Entry.Type, width: Int = RoutingTuning.workers) -> (entries: [Entry], version: Int)? {
        guard bytes.count >= 1 << 16, width > 1, let (spans, version) = entrySpans(bytes) else { return nil }
        let parts = Database.decodingParts(spans.count, perPart: 64)
        guard parts.count > 1, let decoded = try? ParallelWork.orderedMap(parts, width: width, { range -> [Entry] in
            var list = Data("[".utf8)
            list.append(bytes[spans[range.lowerBound].lowerBound..<spans[range.upperBound - 1].upperBound])
            list.append(UInt8(ascii: "]"))
            let entries = try JSONDecoder().decode([Entry].self, from: list)
            // A span of nothing but spaces reads as no entry in a list of its own, and is refused whole.
            guard entries.count == range.count else { throw CocoaError(.coderReadCorrupt) }
            return entries
        }) else { return nil }
        return (decoded.flatMap { $0 }, version)
    }

    /// Whether `token` is a JSON integer (`-?(0|[1-9][0-9]*)`): `Int` reads "+1" and "01" too, which JSON does not.
    static func isJSONInteger(_ token: Substring) -> Bool {
        var digits = token.utf8[...]
        if digits.first == UInt8(ascii: "-") { digits = digits.dropFirst() }
        guard let first = digits.first, digits.allSatisfy({ (48...57).contains($0) }) else { return false }
        return first != UInt8(ascii: "0") || digits.count == 1
    }

    /// The most levels an entry read in parts may nest, its own braces counted.
    static let deepestEntry = 100

    /// Where each entry of `{"entries":[…],"version":n}` lies in the bytes, and n; nil for any other shape.
    fileprivate static func entrySpans(_ bytes: Data) -> (spans: [Range<Data.Index>], version: Int)? {
        let head = Array("{\"entries\":[".utf8)
        guard bytes.starts(with: head) else { return nil }
        var spans: [Range<Data.Index>] = [], depth = 0, inString = false, escaped = false
        var index = bytes.startIndex + head.count, start = index, end: Data.Index?
        scan: while index < bytes.endIndex {
            let byte = bytes[index]
            if inString {
                if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
            } else {
                switch byte {
                case UInt8(ascii: "\""): inString = true
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    // A part is read two levels shallower than the whole: deep nesting is left to the
                    // whole decoder's depth limit. Real entries nest a few levels.
                    depth += 1
                    guard depth <= deepestEntry else { return nil }
                case UInt8(ascii: "}"), UInt8(ascii: "]") where depth > 0: depth -= 1
                case UInt8(ascii: "]"):
                    // `[…,]`: a comma with no entry after it, which JSON refuses.
                    if index > start { spans.append(start..<index) } else if !spans.isEmpty { return nil }
                    end = index; break scan
                case UInt8(ascii: ",") where depth == 0:
                    guard index > start else { return nil }
                    spans.append(start..<index); start = index + 1
                default: break
                }
            }
            index += 1
        }
        guard let end, let tail = String(data: bytes[(end + 1)...], encoding: .utf8), tail.hasPrefix(",\"version\":"), tail.hasSuffix("}"),
              isJSONInteger(tail.dropFirst(11).dropLast()), let version = Int(tail.dropFirst(11).dropLast()) else { return nil }
        return (spans, version)
    }
}
