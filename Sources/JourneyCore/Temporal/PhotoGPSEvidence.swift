import Foundation

/// Immutable archived metadata, not a continuous GPS recording or proof of a person's presence.
enum PhotoGPSEvidence {
    private struct Entry: Codable {
        let photoID: UUID
        let sourceFolderID: UUID
        let relativePath: String
        let originalContentDigest: String?
        let metadata: PhotoMetadata
        let clock: ClockRevision?
        let time: Date
        let coordinate: GeoCoordinate
        /// The app's estimate for a set-aside reading that the owner confirmed. Absent otherwise, so
        /// bundles without a confirmation keep their exact bytes and identities.
        var confirmedEstimate: GeoCoordinate? = nil
        /// Where the app moved a set-aside reading on its own, with the rule and the readings that
        /// place it. Absent otherwise, so bundles without one keep their exact bytes and identities.
        var automaticCorrection: PhotoFixFusion.Correction? = nil
        /// A rough reading the route passes through (`PhotoFixFusion.standingRough`): kept as a GPS
        /// reading with its stated error and let into the chain past the usual accuracy limit.
        var standingRough: Bool? = nil
    }
    private struct Bundle: Codable { let version: Int; let entries: [Entry] }
    /// `decisions` are the owner's placement choices: a trusted photo keeps its recorded position even
    /// when it looks set aside, and a confirmed one is placed at the app's estimate as a decided place.
    /// Any other set-aside reading with an estimate is placed there as an automatic, inferred position.
    /// `width`: the threads the photos, the readings and the bundle are worked on by; 1 works one at a
    /// time as before. Every width makes the same bytes.
    static func make(trip: TravelTrip, photos: [PhotoRecord], temporal: TemporalSnapshot,
        decisions: PhotoPlacementDecisions = .init(), width: Int = RoutingTuning.workers) throws -> ImportedEvidence? {
        guard let bytes = try encodedEvidence(trip: trip, photos: photos, temporal: temporal, decisions: decisions, width: width) else { return nil }
        return try parse(bytes, width: width)
    }
    static func expectedIdentity(trip: TravelTrip, photos: [PhotoRecord], temporal: TemporalSnapshot,
        decisions: PhotoPlacementDecisions = .init()) throws -> (id: UUID, digest: String)? {
        guard let bytes = try encodedEvidence(trip: trip, photos: photos, temporal: temporal, decisions: decisions, width: RoutingTuning.workers) else { return nil }
        let digest = FileDigest.sha256(bytes)
        return (try stableID("source:\(digest)"), digest)
    }
    private static func encodedEvidence(trip: TravelTrip, photos: [PhotoRecord], temporal: TemporalSnapshot,
        decisions: PhotoPlacementDecisions, width: Int) throws -> Data? {
        let members = Set(trip.photoIDs)
        // A photo in the 임시 보관함 says nothing about where the traveller was until it is taken out.
        // Each photo is read on its own, in parts side by side; the entries are taken in photo order, and
        // the error thrown is the first photo's in order, as one pass over the photos gives.
        let chosen = photos.filter { members.contains($0.id) && !decisions.held.contains($0.id) }
        let found = try ParallelWork.orderedMap(Database.decodingParts(chosen.count, perPart: 8), width: width) { range in try chosen[range].compactMap { photo -> Entry? in
            try Task.checkCancellation()
            // A reading the owner replaced by an estimate after a time change is no place on the journey
            // (`ManualPhotoAnchor.estimated`); the estimate is no route evidence either (`PhotoLocationEvidence`).
            guard temporal.routingLocationRevision(for: photo.id)?.manualAnchor?.isEstimate != true,
                  let latitude = photo.metadata.latitude, let longitude = photo.metadata.longitude,
                  let coordinate = try? GeoCoordinate(latitude: latitude, longitude: longitude),
                  // (0, 0) is what a camera writes when it has no fix: no position, not a place.
                  !coordinate.isNullIsland,
                  let time = try CameraClock.resolve(photo.metadata, parameters: temporal.clockParameters(for: photo.id)).corrected,
                  time >= trip.start, time <= trip.end else { return nil }
            return Entry(photoID: photo.id, sourceFolderID: photo.sourceID, relativePath: photo.relativePath,
                originalContentDigest: photo.contentDigest, metadata: photo.metadata, clock: temporal.clockRevision(for: photo.id), time: time, coordinate: coordinate)
        } }
        var entries = Array(found.joined())
        // Read the cameras together before anything is routed: a linked camera's repeated old
        // position, contradicted by another camera that kept moving, is not a place on the journey.
        // A position the device itself recorded as a rough guess is not one either.
        // The owner's decision wins: a trusted reading stays, a confirmed estimate takes its place.
        var fixes: [PhotoFixFusion.Fix] = entries.map {
            .init(id: $0.photoID, time: $0.time, coordinate: $0.coordinate, camera: $0.metadata.camera ?? "",
                accuracyMeters: $0.metadata.horizontalPositioningErrorMeters)
        }
        // A photo taken where the traveller was not (a received picture from someone far away) is no
        // place on the journey: no move, flight or time zone is made from it unless the owner keeps it.
        // A reading set aside below is judged where the app places it, not where it was recorded.
        // Every rule reads the readings once for all the questions asked of them (`PhotoFixFusion.Reading`).
        var fusion = PhotoFixFusion.Reading(fixes, width: width)
        let elsewhere = fusion.elsewhere(trusted: decisions.trusted, confirmed: decisions.confirmed)
        if !elsewhere.isEmpty {
            entries.removeAll { elsewhere.contains($0.photoID) }
            fixes.removeAll { elsewhere.contains($0.id) }
            fusion = PhotoFixFusion.Reading(fixes, width: width)
        }
        // Any other set-aside reading the others can place is moved there by the app, as an inferred
        // position kept with its rule and witnesses; one they cannot place is left off the route.
        var stale = fusion.setAside.subtracting(decisions.trusted)
        let corrections = stale.isEmpty ? [:] : fusion.explainedEstimates
        // A rough reading the line passes through (far from both neighbours compared with its stated error)
        // keeps its place on the route, as it does on the map (`PhotoFixFusion.standsOnRoute`).
        let standing = fusion.standingRough(corrected: Set(corrections.keys)).subtracting(decisions.trusted)
        stale.subtract(standing)
        for index in entries.indices where standing.contains(entries[index].photoID) { entries[index].standingRough = true }
        for index in entries.indices {
            let id = entries[index].photoID
            guard stale.contains(id), let correction = corrections[id] else { continue }
            if decisions.confirmed.contains(id) { entries[index].confirmedEstimate = correction.coordinate }
            else { entries[index].automaticCorrection = correction }
        }
        // An estimate of this app's own too wide to anchor a route (TripAnalyzer.maximumRouteAnchorUncertaintyMeters)
        // would only cut the move it lies on and leave it unrouted: the photo keeps its place on the maps, not on
        // the route (`PhotoFixFusion.anchorsRoutes`).
        if !stale.isEmpty { entries.removeAll { stale.contains($0.photoID) && $0.confirmedEstimate == nil
            && ($0.automaticCorrection.map(PhotoFixFusion.anchorsRoutes) ?? false) == false } }
        guard !entries.isEmpty else { return nil }
        guard entries.count <= 100_000 else { throw LibraryError.temporal(String(localized: "사진 위치 근거는 한 번에 100,000장까지 정리할 수 있습니다.")) }
        let bytes = try encode(Bundle(version: 1, entries: entries.sorted { $0.photoID.uuidString < $1.photoID.uuidString }), width: width)
        guard bytes.count <= 64 * 1024 * 1024 else { throw LibraryError.temporal(String(localized: "사진 위치 근거 묶음의 크기를 확인할 수 없습니다.")) }
        return bytes
    }
    static func parse(_ bytes: Data, sourceID: UUID? = nil, width: Int = RoutingTuning.workers) throws -> ImportedEvidence {
        guard !bytes.isEmpty, bytes.count <= 64 * 1024 * 1024 else { throw LibraryError.temporal(String(localized: "사진 위치 근거 묶음의 크기를 확인할 수 없습니다.")) }
        let bundle = try decodeBundle(bytes, width: width)
        guard bundle.version == 1, (1...100_000).contains(bundle.entries.count),
              Set(bundle.entries.map(\.photoID)).count == bundle.entries.count,
              bundle.entries.map(\.photoID) == bundle.entries.map(\.photoID).sorted(by: { $0.uuidString < $1.uuidString }),
              try encode(bundle, width: width) == bytes else { throw LibraryError.temporal(String(localized: "사진 위치 근거의 버전·구성·원문이 일치하지 않습니다.")) }
        let digest = FileDigest.sha256(bytes), id = try stableID("source:\(digest)")
        guard sourceID == nil || sourceID == id else { throw LibraryError.temporal(String(localized: "사진 위치 근거 ID가 원문과 일치하지 않습니다.")) }
        // Each entry is checked on its own, in parts side by side; the points keep entry order, and the
        // error thrown is the first entry's in order, as one pass over the entries gives.
        let entries = bundle.entries
        let points = try ParallelWork.orderedMap(Database.decodingParts(entries.count, perPart: 32), width: width) { range in try entries[range].map { entry -> TrackObservation in
            try Task.checkCancellation()
            guard entry.metadata.hasValidHorizontalError, !entry.relativePath.isEmpty, entry.relativePath.utf8.count <= 8192,
                  entry.clock == nil || entry.clock?.photoID == entry.photoID,
                  entry.time.timeIntervalSince1970.isFinite,
                  let latitude = entry.metadata.latitude, let longitude = entry.metadata.longitude,
                  try GeoCoordinate(latitude: latitude, longitude: longitude) == entry.coordinate,
                  try CameraClock.resolve(entry.metadata, parameters: entry.clock?.parameters).corrected == entry.time else {
                throw LibraryError.temporal(String(localized: "사진의 보관된 시각·GPS와 위치 근거가 일치하지 않습니다."))
            }
            if let digest = entry.originalContentDigest {
                guard digest.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                    throw LibraryError.temporal(String(localized: "사진 원본의 보관된 해시 형식을 확인할 수 없습니다."))
                }
            }
            // A camera model is only a conservative boundary label, not a unique device identity.
            let camera = entry.metadata.camera.flatMap { $0.isEmpty ? nil : $0 } ?? entry.photoID.uuidString
            if let estimate = entry.confirmedEstimate {
                // A place the owner decided on, not a GPS reading: kept apart from embedded positions.
                _ = try GeoCoordinate(latitude: estimate.latitude, longitude: estimate.longitude)
                return TrackObservation(sourceID: id, segmentID: "photo:\(entry.sourceFolderID):\(camera)",
                    timestamp: entry.time, coordinate: estimate, accuracyMeters: nil, origin: .humanPhotoPlace,
                    sourcePath: "photos/\(entry.photoID.uuidString)/humanPlace", id: try stableID("point:\(digest):\(entry.photoID)"))
            }
            if let correction = entry.automaticCorrection {
                // The app's own correction: inferred, kept apart from GPS readings and from the owner's places.
                // Its radius goes with it, so a device's rough guess placed wide breaks the route into an
                // unconfirmed gap. A wide estimate of this app's own is not here (`PhotoFixFusion.anchorsRoutes`).
                guard entry.confirmedEstimate == nil, !correction.witnessIDs.isEmpty else {
                    throw LibraryError.temporal(String(localized: "자동 보정한 사진 위치의 근거를 확인할 수 없습니다."))
                }
                let estimate = try GeoCoordinate(latitude: correction.coordinate.latitude, longitude: correction.coordinate.longitude)
                return TrackObservation(sourceID: id, segmentID: "photo:\(entry.sourceFolderID):\(camera)",
                    timestamp: entry.time, coordinate: estimate, accuracyMeters: correction.radiusMeters, origin: .automaticPhotoPlace,
                    sourcePath: "photos/\(entry.photoID.uuidString)/automaticPlace", id: try stableID("point:\(digest):\(entry.photoID)"))
            }
            if entry.standingRough == true {
                guard (entry.metadata.horizontalPositioningErrorMeters ?? 0) <= PhotoFixFusion.roughestMeters else {
                    throw LibraryError.temporal(String(localized: "동선에 포함한 사진 위치의 오차가 한도를 넘습니다."))
                }
            }
            return TrackObservation(sourceID: id, segmentID: "photo:\(entry.sourceFolderID):\(camera)",
                timestamp: entry.time, coordinate: entry.coordinate, accuracyMeters: entry.metadata.horizontalPositioningErrorMeters, origin: .photoGPS,
                sourcePath: "photos/\(entry.photoID.uuidString)/\(entry.standingRough == true ? TrackObservation.standingRoughPathName : "embeddedGPS")", id: try stableID("point:\(digest):\(entry.photoID)"))
        } }.flatMap { $0 }
        let warnings = ["사진 EXIF에 보관된 촬영 위치와 해석 가능한 시각만 사용합니다. 연속 GPS 트랙·실제 이동 경로·방문 확정이 아닙니다.",
            "수평 오차는 보관된 EXIF 값이 있는 사진에만 표시합니다. 사진 사이의 체류·이동과 카메라 표시는 검토할 가설이며 기기나 여행자 신원을 증명하지 않습니다."]
        return ImportedEvidence(source: EvidenceSource(id: id, title: "여행 사진의 EXIF 위치 · \(points.count)장", kind: .photoGPS,
            contentDigest: digest, importedAt: Date(), pointCount: points.count, warnings: warnings),
            points: points.sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp },
            rawData: bytes, intervals: [])
    }
    /// The automatic corrections a bundle routes on: for each photo, where it said it was and where
    /// the app placed it, by which rule and readings.
    static func automaticCorrections(in bytes: Data) throws -> [AutomaticPhotoCorrection] {
        try decodeBundle(bytes, width: RoutingTuning.workers).entries.compactMap { entry in
            entry.automaticCorrection.map { .init(photoID: entry.photoID, time: entry.time, recorded: entry.coordinate, correction: $0) }
        }
    }
    /// The bundle's bytes, as one encoder writes them; a long list is encoded a part at a time side by
    /// side (`EvidenceBundleParts`). `width` 1 encodes it whole, as before.
    private static func encode(_ bundle: Bundle, width: Int) throws -> Data {
        func whole() throws -> Data { let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return try encoder.encode(bundle) }
        guard width > 1 else { return try whole() }
        return try EvidenceBundleParts.encode(bundle.entries, version: bundle.version, width: width, whole: whole)
    }
    /// The bundle the bytes hold. Bytes as `encode` writes them are decoded a part of the list at a time
    /// side by side; anything else, any part that does not decode, and `width` 1 decode them whole as before.
    private static func decodeBundle(_ bytes: Data, width: Int) throws -> Bundle {
        func whole() throws -> Bundle { try JSONDecoder().decode(Bundle.self, from: bytes) }
        guard let (entries, version) = EvidenceBundleParts.decode(bytes, as: Entry.self, width: width) else { return try whole() }
        let bundle = Bundle(version: version, entries: entries)
        if RoutingTuning.verifies {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let parted = try encoder.encode(bundle), single = try encoder.encode(whole())
            precondition(parted == single, "photo GPS evidence decoded in parts differs")
        }
        return bundle
    }
    static func stableID(_ value: String) throws -> UUID {
        try PhotoEvidenceIdentifier.make("journey-photo-gps-v1:\(value)")
    }
}
