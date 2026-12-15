import Foundation

/// Two groups of embedded photo locations with incompatible timestamps.
/// This is a request to compare sources, never a flight hypothesis or a route.
public struct AirportPhotoClockComparison: Identifiable, Sendable {
    public struct Photo: Identifiable, Sendable {
        public let id: UUID
        public let time: Date
        public let coordinate: GeoCoordinate
    }
    public struct Stop: Sendable {
        public let airport: AirportPlace
        public var photos: [Photo]
    }
    public let id: String
    public let first: Stop
    public let second: Stop
    public let separationMeters: Double
    public let recordedSeconds: Double

    /// Change just the comparison. This carries no boarding decision or estimated coordinates.
    public struct Pair: Sendable {
        public let first: Photo
        public let second: Photo
        public let seconds: Double
        public let conflictsWithDistance: Bool
    }

    public func compare(firstPhotoID: UUID?, secondPhotoID: UUID?) -> Pair? {
        let a = firstPhotoID.flatMap { id in first.photos.first { $0.id == id } } ?? first.photos.last
        let b = secondPhotoID.flatMap { id in second.photos.first { $0.id == id } } ?? second.photos.first
        guard let a, let b, firstPhotoID == nil || a.id == firstPhotoID,
              secondPhotoID == nil || b.id == secondPhotoID else { return nil }
        let seconds = b.time.timeIntervalSince(a.time)
        return Pair(first: a, second: b, seconds: seconds,
                    conflictsWithDistance: Self.hasTimeConflict(metres: separationMeters, seconds: seconds))
    }

    private static func hasTimeConflict(metres: Double, seconds: Double) -> Bool {
        seconds >= 0 && metres >= 300_000 && metres - 10_000 > 500 * seconds
    }

    public func occurs(in day: TripRecallDay) -> Bool {
        first.photos.contains { day.contains($0.time) } || second.photos.contains { day.contains($0.time) }
    }

    struct Builder {
        let members: Set<UUID>
        private var previous: Stop?
        private var current: Stop?
        private var seen = Set<UUID>()
        private var comparisons: [AirportPhotoClockComparison] = []
        init(members: Set<UUID>) { self.members = members }

        mutating func append(_ point: TrackObservation, airport: AirportPlace) {
            // Passing a third airport breaks the pair even if that contact has no photo.
            if current?.airport.id != airport.id {
                finishStop()
                current = Stop(airport: airport, photos: [])
            } else if let last = current?.photos.last, point.timestamp.timeIntervalSince(last.time) > 24 * 3600 {
                interrupt()
                current = Stop(airport: airport, photos: [])
            }
            guard point.origin == .photoGPS, let id = point.recallPhotoID,
                  members.contains(id), seen.insert(id).inserted else { return }
            current?.photos.append(Photo(id: id, time: point.timestamp, coordinate: point.coordinate))
        }

        mutating func interrupt() { finishStop(); previous = nil }
        mutating func finish() -> [AirportPhotoClockComparison] { finishStop(); return comparisons }

        private mutating func finishStop() {
            defer { previous = current; current = nil; seen.removeAll(keepingCapacity: true) }
            guard comparisons.count < 100, let a = previous, let b = current, a.airport.id != b.airport.id,
                  a.photos.count >= 2, b.photos.count >= 2,
                  let last = a.photos.last, let first = b.photos.first else { return }
            let seconds = first.time.timeIntervalSince(last.time)
            let distance = GeoMath.distance(a.airport.coordinate, b.airport.coordinate)
            // Allow for the full 5 km matching radius on BOTH sides.
            guard AirportPhotoClockComparison.hasTimeConflict(metres: distance, seconds: seconds) else { return }
            comparisons.append(.init(id: "\(last.id):\(first.id)", first: a, second: b,
                separationMeters: distance, recordedSeconds: seconds))
        }
    }
}
