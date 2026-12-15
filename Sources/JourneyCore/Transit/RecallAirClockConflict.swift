import Foundation

/// An implausibly short interval between distant observations, not an air leg.
public struct RecallAirClockConflict: Identifiable, Sendable {
    public var id: UUID { earlier.id }
    public let earlier: TrackObservation
    public let later: TrackObservation
    public let preceding: [TrackObservation]
    public let following: [TrackObservation]
    public var distanceMeters: Double { GeoMath.distance(earlier.coordinate, later.coordinate) }

    public static func detect(in workspace: TripWorkspace) throws -> [Self] {
        guard !workspace.isHistorical, !workspace.isAnalysisStale, workspace.analysis != nil else { return [] }
        let trip = workspace.revision.trip
        let points = workspace.observations.filter {
            $0.origin != .timelineDerived && ($0.accuracyMeters ?? 0) <= 200 &&
                $0.timestamp >= trip.start && $0.timestamp <= trip.end
        }.sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp }
        var conflicts: [Self] = []
        for index in points.indices.dropLast() {
            try Task.checkCancellation()
            let earlier = points[index], later = points[index + 1]
            guard earlier.origin == .photoGPS || later.origin == .photoGPS else { continue }
            let elapsed = later.timestamp.timeIntervalSince(earlier.timestamp)
            let distance = GeoMath.distance(earlier.coordinate, later.coordinate)
            // Review only unusually fast intercity jumps, not gaps that merely lack a route.
            // The 500 m/s bound is also used to break continuous observation chains.
            guard elapsed >= 0, elapsed < 3600, distance >= 80_000,
                  elapsed == 0 || distance / elapsed > 500 else { continue }
            let preceding = points[max(0, index - 3)..<index].filter {
                earlier.timestamp.timeIntervalSince($0.timestamp) <= 900
            }
            let following = points[(index + 2)..<min(points.count, index + 5)].filter {
                $0.timestamp.timeIntervalSince(later.timestamp) <= 900
            }
            conflicts.append(.init(earlier: earlier, later: later, preceding: preceding, following: following))
            if conflicts.count == 100 { break }
        }
        return conflicts
    }
}
