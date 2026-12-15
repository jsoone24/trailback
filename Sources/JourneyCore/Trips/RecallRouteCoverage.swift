import Foundation

/// A complete ledger of analysis intervals. It contains no connector geometry
/// and never labels a route hypothesis as confirmed travel.
public struct RecallRouteCoverage: Identifiable, Sendable {
    public enum State: String, Sendable {
        case reviewed, candidate, partial, missingNetwork, notCalculated
        case calculationFailed, calculatedTimeConflict, nearby, needsEvidence, userUnknown, staleEvidence, sourceInvalid
        case restrictedAccess

        public var canRetryWithRoadFile: Bool {
            self == .calculationFailed || self == .calculatedTimeConflict
        }

        /// A retained extract's bounds can cover an interval without offering
        /// a usable path. A new source is still worth testing in that case.
        public var canPreviewNewRoadFile: Bool {
            self == .missingNetwork || self == .notCalculated || canRetryWithRoadFile
        }
    }
    public let id: UUID
    public let start: Date
    public let end: Date
    public let kind: MovementCandidate.Kind
    public let state: State
    public let detail: String
    public let availableDatasetIDs: [UUID]
    public let proposalID: UUID?
    public struct CalculationNote: Identifiable, Sendable {
        public let id: UUID
        public let mode: RoadMode
        public let sourceTitle: String
        public let maximumSnapDistance: Double
        public let reason: String
        public let isTimeConflict: Bool
        public let timingConflict: TimingConflict?
    }
    public struct TimingConflict: Sendable {
        public struct Endpoint: Identifiable, Sendable {
            public let id: UUID
            public let timestamp: Date
            public let photoID: UUID?
            public let origin: TrackObservation.Origin
            public let coordinate: GeoCoordinate
            public let accuracyMeters: Double?

            init(_ point: TrackObservation) {
                coordinate = point.coordinate
                accuracyMeters = point.accuracyMeters.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
                id = point.id; timestamp = point.timestamp; photoID = point.recallPhotoID; origin = point.origin
            }
        }
        public let earlier: Endpoint
        public let later: Endpoint
        public let minimumSeconds: TimeInterval
        public let conflictingPairCount: Int
        /// Geographic separation of the input observations, not a route distance.
        public let observedSeparationMeters: Double
        public var recordedSeconds: TimeInterval { later.timestamp.timeIntervalSince(earlier.timestamp) }
    }
    public struct EndpointPair: Sendable {
        public let earlier: TimingConflict.Endpoint
        public let later: TimingConflict.Endpoint
        public var seconds: TimeInterval { later.timestamp.timeIntervalSince(earlier.timestamp) }
        public var separationMeters: Double { GeoMath.distance(earlier.coordinate, later.coordinate) }
        /// A lower bound only if both recorded coordinates and times are exact.
        public var directKilometersPerHour: Double? {
            guard seconds.isFinite, seconds > 0 else { return nil }
            let rate = separationMeters / seconds * 3.6
            return rate.isFinite ? rate : nil
        }
    }
    public internal(set) var endpointPair: EndpointPair?
    public internal(set) var calculationNotes: [CalculationNote] = []
    internal var hasPreviousOutOfScopeAttempt = false
    internal var hasUntriedRoadModeSource = false
    public internal(set) var canPreviewPartialExtract = false
    public var canRetryRetainedRoad: Bool { state.canRetryWithRoadFile || hasPreviousOutOfScopeAttempt || hasUntriedRoadModeSource || canPreviewPartialExtract }
    public var calculationNote: CalculationNote? { calculationNotes.first { $0.id == proposalID } }
    public var timingConflict: TimingConflict? { calculationNote?.timingConflict }
}

public struct RecallRouteCoverageSnapshot: Sendable {
    public let tripRevisionID: UUID
    public let analysisID: UUID?
    public let records: [RecallRouteCoverage]
    public let warnings: [String]

    /// Cross-day intervals are visible on each day they overlap. This is a
    /// per-day comparison, so the columns must not be summed for trip totals.
    public func dailySummaries(for days: [TripRecallDay], map: RecallMapSnapshot?) -> [RecallDayCoverageSummary] {
        days.map { day in
            var counts: [RecallRouteCoverage.State: Int] = [:]
            for record in records where day.overlaps(start: record.start, end: record.end) {
                counts[record.state, default: 0] += 1
            }
            let transport = map?.reviewedTransportLayers(in: .init(days: [day], included: nil)).count
            return RecallDayCoverageSummary(day: day, counts: counts, reviewedTransportCount: transport)
        }
    }
}

public struct RecallDayCoverageSummary: Identifiable, Sendable {
    public var id: String { day.id }
    public let day: TripRecallDay
    public let counts: [RecallRouteCoverage.State: Int]
    /// Nil means the current map is unavailable, rather than zero rendered lines.
    public let reviewedTransportCount: Int?

    public subscript(state: RecallRouteCoverage.State) -> Int { counts[state, default: 0] }
}
