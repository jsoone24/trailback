import Foundation

/// Two retained observations of one shutter event. The rendered file supplied the reviewed clock.
public struct ReviewedShutterPair: Codable, Equatable, Sendable {
    public let rawPhotoID, referencePhotoID, rawPointID, referencePointID: UUID
    public let clockRevisionID: UUID

    static func identify(trip: TravelTrip, photos: [PhotoRecord], moments: [TripPhotoMoment],
                         clocks: [ClockRevision], points: [TrackObservation]) throws -> [Self] {
        let latest = clocks.reduce(into: [UUID: ClockRevision]()) { $0[$1.photoID] = $1 }
        let reviewed = latest.filter { $0.value.rawCompanion?.tripID == trip.id && $0.value.parameters != nil }
        guard !reviewed.isEmpty, !points.isEmpty else { return [] }
        // Recheck current catalog identity, including third siblings outside this trip.
        let refs = try RAWCompanionClock.candidates(photos: photos, trip: trip,
            revisions: latest.compactMap { reviewed[$0.key] == nil ? $0.value : nil }, changed: [])
        let live = Dictionary(uniqueKeysWithValues: moments.map { ($0.id, $0) })
        let byPhoto = points.reduce(into: [UUID: [TrackObservation]]()) { index, point in
            if point.origin == .photoGPS, let id = point.recallPhotoID { index[id, default: []].append(point) }
        }
        struct Instant: Hashable { let source: UUID; let time: Date }
        let counts = points.reduce(into: [Instant: Int]()) { $0[Instant(source: $1.sourceID, time: $1.timestamp), default: 0] += 1 }
        var pairs = [Self]()
        for item in refs {
            try Task.checkCancellation()
            guard let revision = reviewed[item.id], let evidence = revision.rawCompanion,
                  revision.parameters == item.parameters, evidence.referenceID == item.reference.id,
                  evidence.rawDigest == item.raw.contentDigest, evidence.referenceDigest == item.reference.contentDigest,
                  evidence.referencePath == item.reference.relativePath, evidence.wallTime == item.raw.metadata.capturedAt,
                  evidence.offset == item.offset,
                  let raw = live[item.id], let ref = live[item.reference.id],
                  raw.locationBasis == .embedded, ref.locationBasis == .embedded,
                  raw.clockRevisionID == revision.id, raw.time == item.instant, ref.time == item.instant,
                  let aa = byPhoto[raw.id], aa.count == 1, let a = aa.first,
                  let bb = byPhoto[ref.id], bb.count == 1, let b = bb.first,
                  a.sourceID == b.sourceID, a.segmentID == b.segmentID,
                  a.timestamp == item.instant, b.timestamp == item.instant,
                  counts[Instant(source: a.sourceID, time: a.timestamp)] == 2,
                  a.coordinate == raw.coordinate, b.coordinate == ref.coordinate,
                  (a.accuracyMeters ?? 0) <= TripAnalyzer.maximumRouteAnchorUncertaintyMeters,
                  (b.accuracyMeters ?? 0) <= TripAnalyzer.maximumRouteAnchorUncertaintyMeters,
                  GeoMath.distance(a.coordinate, b.coordinate) <= 1 else { continue }
            pairs.append(Self(rawPhotoID: raw.id, referencePhotoID: ref.id, rawPointID: a.id,
                              referencePointID: b.id, clockRevisionID: revision.id))
        }
        return pairs.sorted { $0.rawPhotoID.uuidString < $1.rawPhotoID.uuidString }
    }
}
