import Foundation

extension FerryAnchorPreview {
    /// The selected road interval must be fully covered. Touching or nearby
    /// sailings from another part of the day are not alternatives for it.
    public func covers(_ interval: DateInterval) -> Bool {
        Self.covers(interval, from: departure.timestamp, to: arrival.timestamp)
    }

    static func covers(_ interval: DateInterval, from departure: Date, to arrival: Date) -> Bool {
        departure <= interval.start && interval.end <= arrival &&
            (interval.duration > 0 || (departure < interval.start && interval.end < arrival))
    }

    public struct RecordOffset: Identifiable, Sendable {
        public let id: UUID
        public let photoID: UUID?
        public let timestamp: Date
        public let coordinate: GeoCoordinate
        public let origin: TrackObservation.Origin
        public let meters: Double
        public let nearEndpoint: Bool
    }
    public struct ObservationComparison: Sendable {
        public let records: [RecordOffset]
        public let close: Int
        public var interiorClose: Int { records.count { $0.meters <= 100 && !$0.nearEndpoint } }
        public let compared: Int
        public let skipped: Int
        public let maximumOffset: Double?
    }

    /// Compare the recorded positions to the published line; never change a
    /// photo, add a waypoint to the line or treat proximity as boarding.
    public func compareIntermediate(_ observations: [TrackObservation], path: TransportNetworkPath) throws -> ObservationComparison {
        let candidates = observations.filter { departure.timestamp < $0.timestamp && $0.timestamp < arrival.timestamp }
        let points = candidates.filter { $0.origin != .timelineDerived && ($0.accuracyMeters ?? 0) <= 200 }
        let edges = path.geometry.count - 1
        guard edges > 0, points.isEmpty || edges <= 500_000 / points.count else {
            throw LibraryError.temporal(String(localized: "자료가 많거나 항로 모양이 불완전해 중간 기록의 거리를 확인하지 못했습니다."))
        }
        var close = 0, maxOffset: Double?
        var records = [RecordOffset]()
        for point in points {
            try Task.checkCancellation()
            var nearest = Double.infinity
            for i in 0..<edges {
                if i.isMultiple(of: 256) { try Task.checkCancellation() }
                if let offset = GeoMath.project(point.coordinate, onto: path.geometry[i], to: path.geometry[i + 1]) {
                    nearest = min(nearest, offset.distanceMeters)
                }
            }
            guard nearest.isFinite else { continue }
            let nearEndpoint = [path.geometry[0], path.geometry[edges]].contains { GeoMath.distance(point.coordinate, $0) <= 100 }
            records.append(.init(id: point.id, photoID: point.recallPhotoID, timestamp: point.timestamp, coordinate: point.coordinate, origin: point.origin, meters: nearest, nearEndpoint: nearEndpoint))
            if nearest <= 100 { close += 1 }
            maxOffset = max(maxOffset ?? 0, nearest)
        }
        records.sort { ($0.timestamp, $0.id.uuidString) < ($1.timestamp, $1.id.uuidString) }
        return .init(records: records, close: close, compared: records.count, skipped: candidates.count - records.count, maximumOffset: maxOffset)
    }
}
