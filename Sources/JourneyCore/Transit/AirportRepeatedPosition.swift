import Foundation

extension AirportPhotoClockComparison {
    public enum Boundary: Sendable { case departure, arrival }

    /// A pattern at the edge of an already conflicting comparison; never a corrected location or a flight.
    public struct RepeatedPosition: Sendable {
        public let photos: [Photo]           // always chronological
        public let camera: String
        public let offsets: [String]         // recorded EXIF offsets in first-seen order
        public let alternative: Photo?       // adjacent photo with a different embedded position
        public let corroboratingPhoto: Photo? // another camera model nearby, not device identity
    }

    public func repeatedPosition(at side: Boundary, metadata: [UUID: PhotoMetadata],
                                 excluding: Set<UUID> = []) -> RepeatedPosition? {
        // Walk from the transition outward. A missing or changed picture breaks a run.
        let ordered = side == .departure ? Array(first.photos.reversed()) : second.photos
        func evidence(_ p: Photo) -> (coordinate: GeoCoordinate, camera: String, offset: String?)? {
            guard !excluding.contains(p.id), let m = metadata[p.id], let lat = m.latitude, let lon = m.longitude,
                  let coordinate = try? GeoCoordinate(latitude: lat, longitude: lon),
                  coordinate == p.coordinate, let name = m.camera?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return nil }
            return (coordinate, name, CameraClock.offsetZone(m.timezoneOffset) != nil ? m.timezoneOffset : nil)
        }
        guard let edge = ordered.first, let original = evidence(edge) else { return nil }
        let run = ordered.prefix { p in
            guard let value = evidence(p) else { return false }
            return value.coordinate == original.coordinate && value.camera == original.camera
        }
        guard run.count >= 3, let far = run.last, abs(far.time.timeIntervalSince(edge.time)) >= 1800 else { return nil }
        let chronological = side == .departure ? Array(run.reversed()) : Array(run)
        var offsets: [String] = []
        for p in chronological {
            if let offset = evidence(p)?.offset, !offsets.contains(offset) { offsets.append(offset) }
        }
        var alternative: Photo?, corroborating: Photo?
        if run.count < ordered.count {
            let other = ordered[run.count]
            if let anchor = evidence(other), anchor.coordinate != original.coordinate, other.time != far.time {
                alternative = other
                // Search only on the outside of the repeated run. Prefer the closest time.
                for p in ordered.dropFirst(run.count + 1) {
                    guard abs(p.time.timeIntervalSince(other.time)) <= 600 else { break }
                    if let supporting = evidence(p), supporting.camera.caseInsensitiveCompare(anchor.camera) != .orderedSame,
                       supporting.coordinate != original.coordinate,
                       GeoMath.distance(supporting.coordinate, anchor.coordinate) <= 500 {
                        corroborating = p; break
                    }
                }
            }
        }
        return .init(photos: chronological, camera: original.camera, offsets: offsets,
                     alternative: alternative, corroboratingPhoto: corroborating)
    }
}

public extension AirportPhotoClockComparison.Pair {
    /// Membership follows resolved trip instants, including GPS-less photos. No flight/position assignment.
    func interveningPhotos(in moments: [TripPhotoMoment], excluding: Set<UUID>) -> [TripPhotoMoment] {
        guard first.time < second.time else { return [] }
        return moments.filter { p in
            guard p.id != first.id, p.id != second.id, !excluding.contains(p.id), let t = p.time else { return false }
            return first.time < t && t < second.time
        }.sorted { ($0.time!, $0.id.uuidString) < ($1.time!, $1.id.uuidString) }
    }
}

/// Local photo locations on one side of a long-distance airport comparison. No geometry connects these sites.
public struct AirportComparisonPhotoSite: Identifiable, Sendable {
    public var id: UUID { photoIDs[0] }
    public let coordinate: GeoCoordinate
    public let distanceMeters: Double
    public private(set) var photoIDs: [UUID]
    public let firstTime: Date

    public static func sites(near airport: AirportPlace, pair: AirportPhotoClockComparison.Pair, separation: Double,
                             moments: [TripPhotoMoment], excluding: Set<UUID>) -> [Self] {
        struct Key: Hashable { let latitude, longitude: Double }
        let radius = min(100_000, separation / 8) // A local view; keep the two airports' contexts disjoint.
        var index: [Key: Int] = [:], sites: [Self] = []
        let sorted = moments.compactMap { p -> (TripPhotoMoment, Date, GeoCoordinate)? in
            guard p.locationBasis == .embedded, let c = p.coordinate, let time = p.time, !excluding.contains(p.id),
                  time >= pair.first.time, time <= pair.second.time else { return nil }
            return (p, time, c)
        }.sorted { ($0.1, $0.0.id.uuidString) < ($1.1, $1.0.id.uuidString) }
        for (p, time, c) in sorted {
            let key = Key(latitude: c.latitude, longitude: c.longitude)
            if let i = index[key] { sites[i].photoIDs.append(p.id); continue }
            let meters = GeoMath.distance(c, airport.coordinate)
            guard meters <= radius else { continue }
            index[key] = sites.count
            sites.append(.init(coordinate: c, distanceMeters: meters, photoIDs: [p.id], firstTime: time))
        }
        return sites
    }
}
