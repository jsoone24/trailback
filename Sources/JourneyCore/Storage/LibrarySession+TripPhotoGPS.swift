import Foundation
import CryptoKit

extension LibrarySession {
    /// Called within the analysis transaction. Old sources are retained, never overwritten.
    func linkTripPhotoGPS(tripID: UUID, includeHumanPlaces: Bool = false, includeReviewedEstimates: Bool = false) throws {
        guard let revision = try currentTrip(id: tripID) else { throw LibraryError.temporal(String(localized: "여행을 찾을 수 없습니다.")) }
        let temporal = try temporalSnapshot(includePhotoGPS: true)
        let photos = try database.photos()
        let decisions = try photoPlacementDecisions(tripID: tripID)
        let prepared = try includeHumanPlaces ? PhotoLocationEvidence.make(trip: revision.trip, photos: photos, temporal: temporal,includeReviewedEstimates:includeReviewedEstimates, decisions: decisions) : PhotoGPSEvidence.make(trip: revision.trip, photos: photos, temporal: temporal, decisions: decisions)
        // What the app moved on its own is kept as automatic location revisions, with rule and readings.
        let corrections = try prepared.map { evidence in
            evidence.source.kind == .photoLocations ? try PhotoLocationEvidence.automaticCorrections(in: evidence.rawData)
                : try PhotoGPSEvidence.automaticCorrections(in: evidence.rawData)
        } ?? []
        try recordAutomaticPhotoPlacements(tripID: tripID, corrections: corrections)
        let oldPhotoSources = Set(temporal.sources.filter { $0.kind.isPhotoEvidence }.map(\.id))
        var ids = Set(revision.trip.evidenceSourceIDs).subtracting(oldPhotoSources)
        if let prepared {
            if let existing = temporal.sources.first(where: { $0.id == prepared.source.id }) {
                guard existing.kind == prepared.source.kind, existing.contentDigest == prepared.source.contentDigest else { throw LibraryError.temporal(String(localized: "사진 위치 근거 ID가 다른 출처와 충돌합니다.")) }
                try verifyTripPhotoGPSSources([existing.id], temporal: temporal)
            } else { try database.insertEvidenceWithinTransaction(prepared) }
            ids.insert(prepared.source.id)
        }
        guard ids != Set(revision.trip.evidenceSourceIDs) else { return }
        _ = try saveTrip(id: tripID, title: revision.trip.title, start: revision.trip.start, end: revision.trip.end,
            timeZoneID: revision.trip.timeZoneID, photoIDs: revision.trip.photoIDs, evidenceSourceIDs: Array(ids))
    }
    private func verifyPhotoSourceKinds(_ ids: Set<UUID>, temporal: TemporalSnapshot) throws {
        let sources = Dictionary(uniqueKeysWithValues: temporal.sources.map { ($0.id,$0) })
        for point in temporal.points where ids.contains(point.sourceID) && point.origin.isPhotoEvidence {
            guard sources[point.sourceID]?.kind.isPhotoEvidence == true else {
                throw LibraryError.temporal(String(localized: "사진 위치 근거와 출처 분류가 일치하지 않습니다."))
            }
        }
    }
    func verifyTripPhotoGPSSources(_ ids: Set<UUID>, temporal: TemporalSnapshot) throws {
        try verifyPhotoSourceKinds(ids, temporal: temporal)
        guard ids.isSubset(of: Set(temporal.sources.map(\.id))) else { throw LibraryError.temporal(String(localized: "여행에 연결한 위치 근거 출처가 없습니다.")) }
        var aiReferences:[AIPhotoPlaceReference] = []
        var geotagProofs:[PhotoGeotagRouteEvidence.Proof] = []
        var mapPlaces:[PhotoMapPlaceReference] = []
        for source in temporal.sources where ids.contains(source.id) && source.kind.isPhotoEvidence {
            // The retained bytes are read and their SHA-256 checked every time, against this same source
            // row: the one the check below is keyed on.
            guard let raw = try rawEvidence(of: source) else { throw LibraryError.temporal(String(localized: "보관한 사진 위치 근거 원문이 없습니다.")) }
            let stored = temporal.points.filter { $0.sourceID == source.id }.sorted { $0.id.uuidString < $1.id.uuidString }
            // Parsing is a function of those bytes and the source's kind, title and id: when they and the
            // stored points are exactly the ones already found to agree, by this build of the app, in this
            // session or an earlier launch, parsing again gives the same answer.
            let check = VerifiedPhotoEvidence.fingerprint(source: source, points: stored)
            if verifiedPhotoEvidence[source.id] != check {
                if VerifiedPhotoEvidence.recorded(sourceID: source.id, in: verifiedEvidenceDirectory) != check {
                    photoEvidenceParses += 1
                    let expected = try EvidenceImporter.parse(raw, kind: source.kind, title: source.title, sourceID: source.id)
                    guard expected.source.contentDigest == source.contentDigest, expected.points.count == source.pointCount,
                          expected.points.sorted(by: { $0.id.uuidString < $1.id.uuidString }) == stored else {
                        throw LibraryError.temporal(String(localized: "보관한 사진 위치 근거와 지점 기록이 일치하지 않습니다."))
                    }
                    VerifiedPhotoEvidence.record(check, sourceID: source.id, in: verifiedEvidenceDirectory)
                }
                if verifiedPhotoEvidence.count >= 8 { verifiedPhotoEvidence.removeAll() }
                verifiedPhotoEvidence[source.id] = check
            }
            if source.kind == .photoLocations {
                let found = try PhotoLocationEvidence.references(in: raw)
                aiReferences += found.ai; geotagProofs += found.geotag; mapPlaces += found.map
            }
        }
        try verifyAIPhotoPlaceReferences(aiReferences)
        try verifyPhotoGeotagRouteProofs(geotagProofs,temporal:temporal)
        try verifyPhotoMapPlaceReferences(mapPlaces, bytesMayBeMissing: true)
    }
    func currentTripSourceIDs(trip: TravelTrip, temporal: TemporalSnapshot, photos: [PhotoRecord]) throws -> Set<UUID> {
        let plan = try tripSourcePlan(trip: trip, temporal: temporal)
        return try finishTripSourceIDs(plan, expected: plan.expected(trip: trip, photos: photos, temporal: temporal), temporal: temporal)
    }

    /// The reads of the session `currentTripSourceIDs` makes before it works out the bundle the trip's
    /// photos make now. That working out is a function of the values read here, so it may run on another
    /// thread while the session reads on.
    func tripSourcePlan(trip: TravelTrip, temporal: TemporalSnapshot) throws -> TripSourcePlan {
        let selected = Set(trip.evidenceSourceIDs)
        guard selected.isSubset(of: Set(temporal.sources.map(\.id))) else { throw LibraryError.temporal(String(localized: "여행에 연결한 위치 근거 출처가 없습니다.")) }
        try verifyPhotoSourceKinds(selected, temporal: temporal)
        let photoSources = temporal.sources.filter { selected.contains($0.id) && $0.kind.isPhotoEvidence }
        guard !photoSources.isEmpty else { return TripSourcePlan(selected: selected, photoSources: [], decided: selected) }
        let includesHumanPlaces = photoSources.contains { $0.kind == .photoLocations }
        let includesReviewed = try photoSources.contains { source in
            guard source.kind == .photoLocations, let raw = try rawEvidence(sourceID:source.id) else { return false }
            return try PhotoLocationEvidence.includesReviewedEstimates(in:raw)
        }
        let decisions: PhotoPlacementDecisions
        do { decisions = try photoPlacementDecisions(tripID: trip.id) }
        catch PhotoGeotagRouteEvidence.CorrectionError.staleClock {
            return TripSourcePlan(selected: selected, photoSources: photoSources, decided: selected.subtracting(photoSources.map(\.id)))
        }
        return TripSourcePlan(selected: selected, photoSources: photoSources, includesHumanPlaces: includesHumanPlaces,
            includesReviewed: includesReviewed, decisions: decisions)
    }

    /// The trip's sources once the expected bundle is known: of its photo sources only the one that is
    /// that bundle stays, checked against its retained bytes.
    func finishTripSourceIDs(_ plan: TripSourcePlan, expected: Result<TripSourcePlan.Expected, Error>, temporal: TemporalSnapshot) throws -> Set<UUID> {
        if let decided = plan.decided { return decided }
        let identity: (id: UUID, digest: String)?
        switch expected {
        case .success(.identity(let found)): identity = found
        // Keep inspection usable and stale. Explicit re-analysis must refuse the old correction.
        case .success(.staleClock): return plan.selected.subtracting(plan.photoSources.map(\.id))
        case .failure(let error): throw error
        }
        let current = Set(plan.photoSources.filter { $0.id == identity?.id && $0.contentDigest == identity?.digest }.map(\.id))
        try verifyTripPhotoGPSSources(current, temporal: temporal)
        return plan.selected.subtracting(plan.photoSources.map(\.id)).union(current)
    }
}

/// What `currentTripSourceIDs` read from the session: values only, so `expected` may run on any thread.
struct TripSourcePlan: Sendable {
    enum Expected: Sendable, Equatable {
        case identity((id: UUID, digest: String)?)
        /// A reviewed estimate no longer matches its photo's clock.
        case staleClock
        static func == (lhs: Expected, rhs: Expected) -> Bool {
            switch (lhs, rhs) {
            case (.staleClock, .staleClock): true
            case (.identity(let a), .identity(let b)): a?.id == b?.id && a?.digest == b?.digest
            default: false
            }
        }
    }
    let selected: Set<UUID>
    let photoSources: [EvidenceSource]
    var includesHumanPlaces = false
    var includesReviewed = false
    var decisions = PhotoPlacementDecisions()
    /// The answer when no bundle needs to be worked out.
    var decided: Set<UUID>? = nil

    /// For the self-check: the same answer, or errors of the same type and description.
    static func same(_ lhs: Result<Expected, Error>, _ rhs: Result<Expected, Error>) -> Bool {
        switch (lhs, rhs) {
        case (.success(let a), .success(let b)): return a == b
        case (.failure(let a), .failure(let b)):
            return ObjectIdentifier(Swift.type(of: a)) == ObjectIdentifier(Swift.type(of: b)) && String(reflecting: a) == String(reflecting: b)
        default: return false
        }
    }

    /// The id and digest of the photo bundle the trip's photos make now; a function of its inputs and
    /// of the values above only. An error other than a stale clock is given back as it was thrown.
    func expected(trip: TravelTrip, photos: [PhotoRecord], temporal: TemporalSnapshot) -> Result<Expected, Error> {
        guard decided == nil else { return .success(.identity(nil)) }
        do {
            if includesHumanPlaces {
                return .success(.identity(try PhotoLocationEvidence.make(trip: trip, photos: photos, temporal: temporal,
                    includeReviewedEstimates: includesReviewed, decisions: decisions).map { ($0.source.id, $0.source.contentDigest) }))
            }
            return .success(.identity(try PhotoGPSEvidence.expectedIdentity(trip: trip, photos: photos, temporal: temporal, decisions: decisions)))
        } catch PhotoGeotagRouteEvidence.CorrectionError.staleClock {
            return .success(.staleClock)
        } catch { return .failure(error) }
    }
}

/// A photo-location source whose retained bytes were parsed and found to give exactly its stored points.
///
/// The record is one SHA-256 over the build of the app that parsed, the source's id, kind, title,
/// content digest and point count, and every stored point, field by field. It is kept between launches
/// as one small file per source: a missing, unreadable or different file only means the bytes are parsed
/// again, and a new build of the app parses every source again once.
enum VerifiedPhotoEvidence {
    /// Raise when `EvidenceImporter` reads photo-location evidence differently.
    static let rulesVersion = 1

    static var directory: URL? {
        // Test runs parse every time and leave nothing in the user's cache folder.
        let process = ProcessInfo.processInfo.processName
        guard !process.contains("xctest"), !process.contains("swiftpm-testing") else { return nil }
        return AppIdentity.cachesFolder?.appendingPathComponent("VerifiedPhotoEvidence", isDirectory: true)
    }

    /// The running executable's size and modification time: replacing the app changes it.
    static let buildStamp: String = {
        guard let url = Bundle.main.executableURL,
              let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let date = values.contentModificationDate else { return "unknown-build" }
        return "\(size)-\(date.timeIntervalSinceReferenceDate.bitPattern)"
    }()

    static func fingerprint(source: EvidenceSource, points: [TrackObservation]) -> String {
        var bytes = Data()
        func put(_ text: String) { let utf8 = Data(text.utf8); put(UInt64(utf8.count)); bytes.append(utf8) }
        func put(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
        func put(_ value: Double) { put(value.bitPattern) }
        func put(_ id: UUID) { withUnsafeBytes(of: id.uuid) { bytes.append(contentsOf: $0) } }
        put("v\(rulesVersion)"); put(buildStamp)
        put(source.id); put(source.kind.rawValue); put(source.title); put(source.contentDigest); put(UInt64(source.pointCount))
        put(UInt64(points.count))
        for point in points {
            put(point.id); put(point.sourceID); put(point.segmentID); put(point.timestamp.timeIntervalSinceReferenceDate)
            put(point.coordinate.latitude); put(point.coordinate.longitude)
            if let accuracy = point.accuracyMeters { put(UInt64(1)); put(accuracy) } else { put(UInt64(0)) }
            put(point.origin.rawValue); put(point.sourcePath)
        }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func file(_ sourceID: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("\(sourceID.uuidString).txt")
    }

    static func recorded(sourceID: UUID, in directory: URL?) -> String? {
        guard let directory, let data = try? Data(contentsOf: file(sourceID, in: directory)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func record(_ fingerprint: String, sourceID: UUID, in directory: URL?) {
        guard let directory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(fingerprint.utf8).write(to: file(sourceID, in: directory), options: .atomic)
    }
}
