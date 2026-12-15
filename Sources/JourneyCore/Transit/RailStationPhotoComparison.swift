import Foundation

/// Two geographic references when no train can be proposed for this interval.
/// Deliberately carries no trip, service time, geometry or saveable candidate.
public struct RailStationPhotoComparison: Identifiable, Sendable {
    public struct Endpoint: Sendable {
        public let station: String
        public let meters: Double
        public let time: Date
        public let photoID: UUID?
        public let coordinate: GeoCoordinate
    }
    public let id: PhotoRailDiscovery.Match.ID
    public let first, last: Endpoint
    public let source, zone: String
    public let outsidePeriod: Bool

    /// Neighbors are context only. Use embedded positions and trip timestamps;
    /// never assign a location to a photograph by proximity in time.
    public func nearbyPhotos(in photos: [TripPhotoMoment], atStart: Bool, excluding: Set<UUID>) -> [TripPhotoMoment] {
        let stop = atStart ? first : last
        return photos.filter { p in
            guard p.locationBasis == .embedded, !excluding.contains(p.id), p.id != stop.photoID,
                  let t = p.time, let c = p.coordinate else { return false }
            let gap = atStart ? stop.time.timeIntervalSince(t) : t.timeIntervalSince(stop.time)
            return (0...1800).contains(gap) && GeoMath.distance(c,stop.coordinate) <= 750
        }.sorted { a,b in
            if a.time == b.time { return a.id.uuidString < b.id.uuidString }
            return atStart ? a.time! > b.time! : a.time! < b.time!
        }
    }

    static func find(points: [TrackObservation], stations: PhotoRailStations, bounds: ClosedRange<Int>,
                     intervals: [DateInterval], movement: UUID, digest: String, source: String, zone: String, outsidePeriod: Bool) -> Self? {
        let a = points[bounds.lowerBound], b = points[bounds.upperBound]
        guard a.timestamp < b.timestamp, intervals.contains(where: {
            $0.start <= a.timestamp && b.timestamp <= $0.end
        }), points.allSatisfy({ !TripAnalyzer.isUncertainPhotoCorrection($0) }),
              RailWindowAnchors.plausibleAccess(points, bounds: bounds) else { return nil }
        let starts = stations.nearby(a, boarding: true), ends = stations.nearby(b, boarding: false)
        guard let start = starts.first, let end = ends.first,
              Set(starts.map { $0.0.id }).isDisjoint(with: ends.map { $0.0.id }),
              (start.0.parentStation ?? start.0.id) != (end.0.parentStation ?? end.0.id),
              let ac = start.0.coordinate, let bc = end.0.coordinate, GeoMath.distance(ac,bc) > 1500,
              a.recallPhotoID != nil || b.recallPhotoID != nil else { return nil }
        return .init(id: .init(movement: movement, digest: digest),
            first: .init(station: start.0.name, meters: start.1, time: a.timestamp, photoID: a.recallPhotoID, coordinate: ac),
            last: .init(station: end.0.name, meters: end.1, time: b.timestamp, photoID: b.recallPhotoID, coordinate: bc),
            source: source, zone: zone, outsidePeriod: outsidePeriod)
    }
}
