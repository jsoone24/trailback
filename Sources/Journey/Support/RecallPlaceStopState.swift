import Foundation
import JourneyCore

/// A gap of the itinerary a 위치 goes into: after one item and before the next, either missing at the
/// start or end of a day. The gap engine's slots (`틈`) hand these to `ArchiveStore.addPlaceStop`.
struct RecallPlaceStopSlot: Equatable, Sendable {
    /// The time of the item before the gap, and where it was, when it has a place.
    var after: Date?
    var afterCoordinate: GeoCoordinate?
    /// The time of the item after the gap, and where it was.
    var before: Date?
    var beforeCoordinate: GeoCoordinate?

    init(after: Date? = nil, afterCoordinate: GeoCoordinate? = nil, before: Date? = nil, beforeCoordinate: GeoCoordinate? = nil) {
        self.after = after; self.afterCoordinate = afterCoordinate; self.before = before; self.beforeCoordinate = beforeCoordinate
    }

    /// ≈ the middle of the gap (`TripPlaceStop.slotTime`).
    var time: Date? { TripPlaceStop.slotTime(after: after, before: before) }
    /// Where a stop at `time` would stand between the two items (`TripPlaceStop.slotCoordinate`).
    func coordinate(at time: Date) -> GeoCoordinate? {
        TripPlaceStop.slotCoordinate(at: time, after: zip(after, afterCoordinate), before: zip(before, beforeCoordinate))
    }
    private func zip(_ time: Date?, _ coordinate: GeoCoordinate?) -> (time: Date, coordinate: GeoCoordinate)? {
        guard let time, let coordinate else { return nil }
        return (time, coordinate)
    }
}

/// What a click on the map does while a 위치 is being placed: the map's `.placing(.placeStop)` mode.
enum RecallPlaceStopPlacing: Equatable, Sendable {
    /// Makes a new stop in this gap, where the map was clicked.
    case new(RecallPlaceStopSlot)
    /// Moves this stop to where the map was clicked.
    case stop(UUID)
    /// Puts this end of a move where the map was clicked (`ArchiveStore.changeHopEnd`).
    case hopEnd(RecallHopEndTarget)

    var stopID: UUID? { if case .stop(let id) = self { id } else { nil } }
}

/// A name the 위치 field offers as the owner types: from the offline place store first, the airports
/// around a flight, Apple's search only when Settings allows it, and the point clicked on the map.
struct RecallPlaceStopCandidate: Identifiable, Equatable, Sendable {
    enum Origin: Equatable, Sendable { case airport, offline, apple, mapPoint }
    let id: String
    let name: String
    /// "공항 · XYZ", "명소", "Apple 지도", "지도에서 찍은 자리".
    let detail: String
    let coordinate: GeoCoordinate
    let kind: TripPlaceStop.Kind
    let source: TripPlaceStop.Source
    let origin: Origin
    /// The place's own (local) name, read after `name` in the list when it is another name. Only shown:
    /// a choice saves `name`.
    var original: String? = nil
}

/// The open trip's 위치: every kept revision (the newest of each stop wins), the stops and suggestions
/// that come from them, and the map's placing mode.
@MainActor @Observable final class RecallPlaceStopState {
    private(set) var tripID: UUID?
    private(set) var revisions: [TripPlaceStop] = []
    /// The stops in the itinerary, in time order.
    private(set) var stops: [TripPlaceStop] = []
    /// The suggestions already added or turned down.
    private(set) var answeredSuggestions: Set<String> = []
    /// A click on the map places a stop (`.placing(.placeStop)`); nil otherwise.
    var placing: RecallPlaceStopPlacing?
    /// The stop whose name field is open in the itinerary.
    var naming: UUID?
    /// Stops made a moment ago and not yet named: Esc in their name field takes them out again.
    var provisional: Set<UUID> = []
    /// Stops made at a guessed point and not yet named or placed: kept here only, out of the library
    /// and the route, until then (`ArchiveStore.beginPlaceStop`).
    var unsaved: Set<UUID> = []
    /// The stop the last kept step made, while no other step of a stop came after it.
    @ObservationIgnored var lastAdded: UUID?
    /// The trip's own places the name field's search reads (`ArchiveStore.placeStopCandidates`).
    @ObservationIgnored var searchTrip = RecallMapSearchTrip.empty
    /// Writes run one after another, in the order they were made; the count names the last.
    @ObservationIgnored var writes: Task<Void, Never>?
    @ObservationIgnored var writeCount = 0
    /// The airports the open trip's flights left from and reached (`ArchiveStore.refreshAirportSuggestions`),
    /// answered or not, and what they were worked out from.
    var airports: [RecallPlaceSuggestion] = []
    /// The spans of the trip's flights, from the last photo on the ground before each to the first after.
    var flights: [DateInterval] = []
    @ObservationIgnored var airportKey = ""
    @ObservationIgnored var airportTask: Task<Void, Never>?
    /// The times of the changes waiting for one recalculation, and the wait.
    @ObservationIgnored var changedTimes: [Date] = []
    @ObservationIgnored var recalculation: Task<Void, Never>?

    func reset(tripID: UUID?, revisions: [TripPlaceStop]) {
        if self.tripID != tripID { placing = nil; naming = nil; provisional = []; unsaved = []; airports = []; flights = []; airportKey = "" }
        self.tripID = tripID
        set(library: revisions)
    }
    func append(_ added: [TripPlaceStop]) { set(revisions + added) }
    /// Reread from the library: the stops kept here only are kept on top of it.
    private func set(library: [TripPlaceStop]) {
        let kept = revisions.filter { unsaved.contains($0.id) }
        set(library + kept)
    }
    private func set(_ all: [TripPlaceStop]) {
        revisions = all
        let current = TripPlaceStop.current(all)
        if current != stops {
            stops = current
            var hasher = Hasher()
            for stop in current { hasher.combine(stop.id); hasher.combine(stop.time); hasher.combine(stop.latitude); hasher.combine(stop.longitude) }
            mapKey = "stops:\(current.count):\(hasher.finalize())"
        }
        let answered = TripPlaceStop.answeredSuggestionKeys(all)
        if answered != answeredSuggestions { answeredSuggestions = answered }
    }
    func stop(_ id: UUID) -> TripPlaceStop? { TripPlaceStop.latest(revisions).first { $0.id == id } }
    /// One string for the stops the map links through: the same while their places and times are.
    private(set) var mapKey = "stops:0"
}
