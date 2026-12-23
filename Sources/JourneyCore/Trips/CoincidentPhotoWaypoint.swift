import Foundation

/// Distinct catalog photos whose embedded records agree exactly. No shared shutter or visit is inferred.
public struct CoincidentPhotoWaypoint: Codable, Equatable, Sendable {
    public struct Member: Codable, Equatable, Sendable {
        public let pointID, photoID: UUID
        public let digest: String
    }
    /// Stable catalog-path order; the first member supplies the actual (never averaged) routing coordinate.
    public let members: [Member]

    static func identify(photos: [PhotoRecord], moments: [TripPhotoMoment], points: [TrackObservation]) throws -> [Self] {
        struct Instant: Hashable { let source: UUID; let time: Date }
        // Only the photos the points name are looked up.
        let named = Set(points.compactMap(\.recallPhotoID))
        let catalog = Dictionary(uniqueKeysWithValues: photos.filter { named.contains($0.id) }.map { ($0.id, $0) })
        let live = Dictionary(uniqueKeysWithValues: moments.map { ($0.id, $0) })
        let instants = Dictionary(grouping: points) { Instant(source: $0.sourceID, time: $0.timestamp) }
        var result = [Self]()
        for cohort in instants.values where cohort.count > 1 {
            try Task.checkCancellation()
            guard let first = cohort.first, let fid = first.recallPhotoID, let reference = catalog[fid],
                  let camera = reference.metadata.camera, !camera.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let wall = reference.metadata.capturedAt, wall.utf8.count == 19,
                  let offset = reference.metadata.timezoneOffset,
                  try CameraClock.resolve(reference.metadata).original == first.timestamp else { continue }
            let folder = (reference.relativePath as NSString).deletingLastPathComponent
            var stems = Set<String>(), digests = Set<String>(), entries = [(String, Member)]()
            for p in cohort {
                guard p.origin == .photoGPS, p.segmentID == first.segmentID, p.coordinate == first.coordinate,
                      let id = p.recallPhotoID, let photo = catalog[id], let moment = live[id],
                      moment.locationBasis == .embedded, moment.coordinate == p.coordinate, moment.time == p.timestamp,
                      moment.clockRevisionID == nil, moment.locationRevisionID == nil, moment.manualAnchor == nil,
                      photo.sourceID == reference.sourceID, photo.metadata.camera == camera,
                      photo.metadata.capturedAt == wall, photo.metadata.timezoneOffset == offset,
                      photo.metadata.latitude == p.coordinate.latitude, photo.metadata.longitude == p.coordinate.longitude,
                      photo.metadata.hasValidHorizontalError,
                      (photo.metadata.horizontalPositioningErrorMeters ?? 0) <= TripAnalyzer.maximumRouteAnchorUncertaintyMeters,
                      (0...TripAnalyzer.maximumRouteAnchorUncertaintyMeters).contains(p.accuracyMeters ?? 0),
                      (photo.relativePath as NSString).deletingLastPathComponent == folder,
                      stems.insert((photo.filename as NSString).deletingPathExtension.lowercased()).inserted,
                      let digest = photo.contentDigest, digest.utf8.count == 64, digest.allSatisfy(\.isHexDigit),
                      digests.insert(digest.lowercased()).inserted else { break }
                entries.append((photo.relativePath, Member(pointID: p.id, photoID: id, digest: digest)))
            }
            if entries.count == cohort.count {
                result.append(Self(members: entries.sorted { $0.0 < $1.0 }.map(\.1)))
            }
        }
        return result.sorted { $0.members[0].photoID.uuidString < $1.members[0].photoID.uuidString }
    }
}
