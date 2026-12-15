import Foundation

/// Time-ordered original offsets from this trip. Built once per comparison batch.
public struct TripClockReferenceIndex: Sendable {
    private struct Entry: Sendable {
        let id: UUID, time: Date, coordinate: GeoCoordinate, camera: String, digest: String?
    }
    private let entries: [Entry]
    private let trip: TravelTrip?
    public init(photos: [PhotoRecord], clockRevisions: [ClockRevision], trip: TravelTrip?) throws {
        guard photos.count <= 100_000, Set(photos.map(\.id)).count == photos.count else {
            throw LibraryError.temporal(String(localized: "시간대 기준 사진 범위를 확인하세요."))
        }
        self.trip = trip
        let members = trip.map { Set($0.photoIDs) }
        let revisions = clockRevisions.reduce(into: [UUID: ClockRevision]()) { $0[$1.photoID] = $1 }
        // Each photo's entry stands alone: worked out in runs of photos side by side, joined in order.
        let run = max(256, photos.count / (RoutingTuning.workers * 4) + 1)
        let values = try ParallelWork.orderedMap(Array(stride(from: 0, to: photos.count, by: run))) { first -> [Entry] in
            try Task.checkCancellation()
            var found: [Entry] = []
            for p in photos[first..<min(first + run, photos.count)] {
                guard members?.contains(p.id) != false, revisions[p.id]?.parameters == nil,
                      let camera = p.metadata.camera?.trimmingCharacters(in: .whitespacesAndNewlines), !camera.isEmpty,
                      p.metadata.timezoneOffset != nil, let lat = p.metadata.latitude, let lon = p.metadata.longitude,
                      let point = try? GeoCoordinate(latitude: lat, longitude: lon),
                      let t = try? CameraClock.resolve(p.metadata).corrected else { continue }
                found.append(.init(id: p.id, time: t, coordinate: point, camera: camera, digest: p.contentDigest))
            }
            return found
        }.flatMap { $0 }
        entries = values.sorted { $0.time < $1.time }
    }

    public func candidates(photo: PhotoRecord, proposedZoneIDs: [String], coordinate: GeoCoordinate?) throws -> [RecordingTimeZoneSuggestions.Candidate] {
        try RecordingTimeZoneSuggestions.resolve(photo: photo, proposedZoneIDs: proposedZoneIDs, trip: trip) { time in
            guard let coordinate, let name = photo.metadata.camera?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return [] }
            let start = time.addingTimeInterval(-1800), end = time.addingTimeInterval(1800)
            var lo = 0, hi = entries.count
            while lo < hi {
                let mid = lo + (hi-lo)/2
                if entries[mid].time < start { lo = mid+1 } else { hi = mid }
            }
            var result: [(id: UUID, correctedTime: Date)] = []
            for e in entries[lo...] {
                if e.time > end { break }
                guard e.id != photo.id, photo.contentDigest == nil || photo.contentDigest != e.digest,
                      name.caseInsensitiveCompare(e.camera) != .orderedSame, GeoMath.distance(coordinate, e.coordinate) <= 500 else { continue }
                result.append((e.id, e.time))
            }
            return result.sorted { (abs($0.correctedTime.timeIntervalSince(time)), $0.id.uuidString) < (abs($1.correctedTime.timeIntervalSince(time)), $1.id.uuidString) }
        }
    }
}
