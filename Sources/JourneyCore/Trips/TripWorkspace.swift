import Foundation

public struct TripWorkspace: Equatable, Sendable {
    public let revision: TripRevision
    public let analysis: TripAnalysis?
    public let isAnalysisStale: Bool
    public let observations: [TrackObservation]
    public let photos: [TripPhotoMoment]
    public let photoNeighborIDs: [UUID: [UUID]]
    public let intervals: [SemanticInterval]
    public let isHistorical: Bool
    /// Modes the owner says were not used on this trip (`TripTravelFacts`).
    public internal(set) var unusedModes: Set<TravelMode> = []
    /// Modes ruled out on single days (`TripTravelFacts.Day`).
    public internal(set) var dayUnusedModes: [TripTravelFacts.Day] = []
    /// The modes ruled out for a move from `start` to `end`: the trip's, and the day's its middle falls in.
    public func unusedModes(from start: Date, to end: Date) -> Set<TravelMode> {
        let middle = start.addingTimeInterval(max(0, end.timeIntervalSince(start)) / 2)
        guard let day = dayUnusedModes.first(where: { $0.start <= middle && middle < $0.end }) else { return unusedModes }
        return unusedModes.union(day.unusedModes)
    }
    /// The modes ruled out on one day of the itinerary.
    public func unusedModes(onDay dayID: String) -> Set<TravelMode> {
        Set(dayUnusedModes.first { $0.dayID == dayID }?.unusedModes ?? [])
    }
    /// The spans of the days the owner says had no flight, for `RecallConnectorBuilder`'s `grounded`.
    public var flightlessDays: [DateInterval] {
        dayUnusedModes.filter { $0.unusedModes.contains(.flight) }.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) }
    }
    /// Whether a day's ruled-out modes are kept with a span other than the day's own now (its zone or
    /// its photos' clocks changed since), so moves would follow them by the old span.
    public func dayUnusedModesDrift(from days: [TripRecallDay]) -> Bool {
        TripTravelFacts.Day.aligned(dayUnusedModes, to: days) != dayUnusedModes
    }
    public internal(set) var coincidentPhotoWaypoints: [CoincidentPhotoWaypoint] = []
    /// The owner's 위치 (`TripPlaceStop`) in the trip's span; each is also in `observations` as a position
    /// the route passes through.
    public internal(set) var placeStops: [TripPlaceStop] = []
    var reviewedShutterPairs: [ReviewedShutterPair] = []
    var analysisPhotos: [TripPhotoMoment]? = nil
}

extension TripTravelFacts.Day {
    /// `stored` with each day's span taken from the day of the same id in `days`; a day not there keeps its own.
    static func aligned(_ stored: [Self], to days: [TripRecallDay]) -> [Self] {
        guard !days.isEmpty else { return stored.sorted { $0.start < $1.start } }
        let byID = Dictionary(days.map { ($0.id, $0.interval) }, uniquingKeysWith: { first, _ in first })
        return stored.map { day in
            guard let interval = byID[day.dayID] else { return day }
            return .init(dayID: day.dayID, start: interval.start, end: interval.end, unusedModes: day.unusedModes)
        }.sorted { $0.start < $1.start }
    }
}
