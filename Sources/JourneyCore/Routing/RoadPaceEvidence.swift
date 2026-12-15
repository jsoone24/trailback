import Foundation

/// Conditional on following this road candidate for the entire interval. Not a measured travel speed.
public struct RoadPaceEvidence: Sendable, Equatable {
    public let metersPerSecond: Double
    public let elapsed: TimeInterval
    public let mode: RoadMode
    public struct ShortRoadMatch: Equatable, Sendable {
        public let observedSeparation, roadMeters, startOffset, endOffset: Double
    }
    public private(set) var shortRoadMatch: ShortRoadMatch?
    public struct Leg: Sendable, Equatable {
        /// Zero-based index into the observations that constrained the candidate.
        public let index: Int
        public let metersPerSecond: Double
        public let meters: Double
        public let elapsed: TimeInterval
        public let lacksEndpointAccuracy: Bool
    }
    public private(set) var fastestLeg: Leg?
    // The existing speed-only mode suggestion stops preferring walking at this value.
    static let walkingReviewSpeed = 2.5
    public var needsWholeWalkReview: Bool { shortRoadMatch == nil && mode == .walking && metersPerSecond >= Self.walkingReviewSpeed }
    public var needsWalkingReview: Bool {
        shortRoadMatch == nil && mode == .walking && max(metersPerSecond, fastestLeg?.metersPerSecond ?? 0) >= Self.walkingReviewSpeed
    }

    public init?(mode: RoadMode, meters: Double, start: Date, end: Date) {
        let duration = end.timeIntervalSince(start)
        guard meters.isFinite, meters > 0, duration.isFinite, duration > 0 else { return nil }
        let rate = meters / duration
        guard rate.isFinite else { return nil }
        self.mode = mode; elapsed = duration; metersPerSecond = rate
    }

    public init?(path: NetworkPath, points: [TrackObservation]) {
        guard points.count == path.waypointNodeIDs.count else { return nil }
        self.init(mode: path.mode, meters: path.distanceMeters, points: points[...], minima: path.minimumLegDurations[...], geometry: path.geometry)
    }

    init?(mode: RoadMode, meters: Double, points: ArraySlice<TrackObservation>, minima: ArraySlice<TimeInterval>, geometry: [GeoCoordinate] = []) {
        guard let first = points.first, let last = points.last,
              zip(points, points.dropFirst()).allSatisfy({ $0.timestamp <= $1.timestamp }) else { return nil }
        self.init(mode: mode, meters: meters, start: first.timestamp, end: last.timestamp)
        // With two observations we can compare like for like. Never assume either offset was traveled.
        if points.count == 2, let a = geometry.first, let b = geometry.last, geometry.count >= 2 {
            let startOffset = GeoMath.distance(first.coordinate, a), endOffset = GeoMath.distance(last.coordinate, b)
            let separation = GeoMath.distance(first.coordinate, last.coordinate)
            if min(startOffset, endOffset) > meters && separation > 2 * meters {
                shortRoadMatch = .init(observedSeparation: separation, roadMeters: meters,
                                       startOffset: startOffset, endOffset: endOffset)
            }
        }
        guard mode == .walking, points.count > 2, minima.count == points.count - 1 else { return }
        // Walking edges all share the same ceiling. Router leg timings therefore retain the
        // exact per-leg road distances even for a path that revisits the same node.
        let distances = minima.map { $0 * RoadRouter.maximumWalkingMetersPerSecond }
        guard distances.allSatisfy({ $0.isFinite && $0 >= 0 }),
              abs(distances.reduce(0, +) - meters) <= max(0.001, meters * 1e-8) else { return }
        var peak: Leg?
        for (i, meters) in distances.enumerated() where meters > 0 {
            let a = points[points.startIndex+i], b = points[points.startIndex+i+1]
            guard let pace = Self(mode: .walking, meters: meters, start: a.timestamp, end: b.timestamp) else { return }
            if pace.metersPerSecond > (peak?.metersPerSecond ?? 0) {
                peak = Leg(index: i, metersPerSecond: pace.metersPerSecond, meters: meters, elapsed: pace.elapsed,
                           lacksEndpointAccuracy: a.accuracyMeters == nil || b.accuracyMeters == nil)
            }
        }
        fastestLeg = peak
    }
}
