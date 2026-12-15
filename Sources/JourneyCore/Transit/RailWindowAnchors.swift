import Foundation

/// Present when the timetable is bracketed by an interior station observation.
public struct RailWindowAnchors: Codable, Equatable, Sendable {
    public let boarding, alighting: UUID

    /// Outside records remain evidence. A speed ceiling can disprove their chronology;
    /// passing it is not a mode estimate and does not create access geometry.
    static func plausibleAccess(_ points: [TrackObservation], bounds: ClosedRange<Int>) -> Bool {
        for i in 1..<points.count where i <= bounds.lowerBound || i > bounds.upperBound {
            let x = points[i - 1], y = points[i]
            guard [x,y].allSatisfy({ !TripAnalyzer.isUncertainPhotoCorrection($0) &&
                ($0.accuracyMeters.map { $0.isFinite && (0...200).contains($0) } ?? true) }) else { return false }
            let seconds = y.timestamp.timeIntervalSince(x.timestamp)
            let minimum = GeoMath.distance(x.coordinate, y.coordinate) - (x.accuracyMeters ?? 0) - (y.accuracyMeters ?? 0)
            guard seconds > 0, minimum <= RoadRouter.maximumDrivingMetersPerSecond * seconds + 1 else { return false }
        }
        return true
    }
}

extension PhotoRailWindow {
    public func anchorRecord(boarding: Bool) -> TrackObservation? {
        guard let stationAnchors else { return boarding ? observations.first : observations.last }
        return observations.first { $0.id == (boarding ? stationAnchors.boarding : stationAnchors.alighting) }
    }
}
