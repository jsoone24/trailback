import Foundation

/// A place the traveller went without a photo (a 위치 in the itinerary): an airport terminal, a sight
/// named from the place store, or a point clicked on the map. The owner set it, or accepted it from a
/// 제안 행, so it is a place the route passes through; it is never a GPS reading, and the lines into and
/// out of it stay inferred or unknown.
///
/// Kept append-only: every change is a new revision of the same `id`, and the newest revision wins. A
/// removed stop, and a suggestion the owner turned down, are revisions too, so ⌘Z only ever appends.
public struct TripPlaceStop: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A place by name or a point on the map.
        case place
        /// Where a flight left from or came down at.
        case airportTerminal
        /// A sight from the place store.
        case landmark
    }
    /// Where the stop's place came from.
    public enum Source: Codable, Equatable, Sendable {
        /// A place of the offline place store, by its key.
        case catalog(key: Int64)
        /// An airport of the trip's airport catalog, by its id (an IATA or ICAO code, or the store's key).
        case airport(id: String)
        /// A click on the map; the name may still be the owner's own.
        case mapPoint
        /// Apple's place search, allowed in Settings.
        case apple
    }
    public enum State: String, Codable, Sendable {
        case active
        /// Taken out of the itinerary (or a suggestion that was added and then taken back).
        case removed
        /// A suggestion the owner turned down with ×: it is not offered again.
        case dismissed
    }

    /// This revision.
    public private(set) var revisionID: UUID
    /// The stop: the same through all its revisions.
    public let id: UUID
    public let tripID: UUID
    public private(set) var name: String
    public private(set) var latitude: Double, longitude: Double
    public private(set) var time: Date
    /// The time is the app's estimate (the middle of the gap it was put in, or the flight's ends),
    /// shown as "≈14:32"; false once the owner typed it.
    public private(set) var timeIsEstimate: Bool
    public private(set) var kind: Kind
    public private(set) var source: Source
    /// The 제안 행 this stop was made from, so the suggestion is not offered again while it stands.
    public let suggestionKey: String?
    public private(set) var state: State
    public private(set) var decidedAt: Date

    public init(id: UUID = UUID(), tripID: UUID, name: String, coordinate: GeoCoordinate, time: Date, timeIsEstimate: Bool,
                kind: Kind, source: Source, suggestionKey: String? = nil, state: State = .active, decidedAt: Date = Date()) {
        revisionID = UUID(); self.id = id; self.tripID = tripID; self.name = name
        latitude = coordinate.latitude; longitude = coordinate.longitude
        self.time = time; self.timeIsEstimate = timeIsEstimate; self.kind = kind; self.source = source
        self.suggestionKey = suggestionKey; self.state = state; self.decidedAt = decidedAt
    }

    public var coordinate: GeoCoordinate? { try? GeoCoordinate(latitude: latitude, longitude: longitude) }
    public var isActive: Bool { state == .active }
    /// The name the itinerary and the map show.
    public var title: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return String(localized: "이름 없는 위치") }
        // The name a stop put by a click on the map keeps until the place store names it: saved and
        // compared as written, shown in the reader's language.
        return trimmed == "지도에서 찍은 자리" ? String(localized: "지도에서 찍은 자리") : trimmed
    }

    /// A new revision of this stop with some fields changed.
    public func revised(name: String? = nil, coordinate: GeoCoordinate? = nil, time: Date? = nil, timeIsEstimate: Bool? = nil,
                        kind: Kind? = nil, source: Source? = nil, state: State? = nil, decidedAt: Date = Date()) -> TripPlaceStop {
        var next = self
        next.revisionID = UUID()
        if let name { next.name = name }
        if let coordinate { next.latitude = coordinate.latitude; next.longitude = coordinate.longitude }
        if let time { next.time = time }
        if let timeIsEstimate { next.timeIsEstimate = timeIsEstimate }
        if let kind { next.kind = kind }
        if let source { next.source = source }
        if let state { next.state = state }
        next.decidedAt = decidedAt
        return next
    }

    /// The newest revision of each stop, in the order the revisions were kept (append order wins a tie).
    public static func latest(_ revisions: [TripPlaceStop]) -> [TripPlaceStop] {
        var newest: [UUID: (index: Int, stop: TripPlaceStop)] = [:]
        for (index, revision) in revisions.enumerated() {
            if let kept = newest[revision.id], kept.stop.decidedAt > revision.decidedAt { continue }
            newest[revision.id] = (index, revision)
        }
        return newest.values.sorted { $0.index < $1.index }.map(\.stop)
    }

    /// The stops in the itinerary now, in time order.
    public static func current(_ revisions: [TripPlaceStop]) -> [TripPlaceStop] {
        latest(revisions).filter(\.isActive).sorted { $0.time != $1.time ? $0.time < $1.time : $0.id.uuidString < $1.id.uuidString }
    }

    /// The suggestions the owner already answered: added (and still in the itinerary) or turned down.
    /// One added and then taken out again is offered again.
    public static func answeredSuggestionKeys(_ revisions: [TripPlaceStop]) -> Set<String> {
        Set(latest(revisions).compactMap { $0.state == .removed ? nil : $0.suggestionKey })
    }

    /// The id a suggestion's stop gets, the same each time it is offered, so its revisions are one stop.
    public static func id(forSuggestion key: String) -> UUID {
        (try? PhotoEvidenceIdentifier.make("trip-place-stop-v1:\(key)")) ?? UUID()
    }

    /// The time a stop put between two items of the itinerary starts with: the middle of the gap, a
    /// minute after the last item at the end of a day, a minute before the first at its start.
    public static func slotTime(after earlier: Date?, before later: Date?) -> Date? {
        if let earlier, let later { return later > earlier ? earlier.addingTimeInterval(later.timeIntervalSince(earlier) / 2) : earlier }
        if let earlier { return earlier.addingTimeInterval(60) }
        return later?.addingTimeInterval(-60)
    }

    /// Where a stop put between two located items starts: on the straight line between them at its
    /// time, or at the one there is.
    public static func slotCoordinate(at time: Date, after earlier: (time: Date, coordinate: GeoCoordinate)?,
                                      before later: (time: Date, coordinate: GeoCoordinate)?) -> GeoCoordinate? {
        guard let a = earlier else { return later?.coordinate }
        guard let b = later else { return a.coordinate }
        let span = b.time.timeIntervalSince(a.time)
        let fraction = span > 0 ? min(1, max(0, time.timeIntervalSince(a.time) / span)) : 0.5
        guard abs(a.coordinate.longitude - b.coordinate.longitude) < 180 else { return fraction < 0.5 ? a.coordinate : b.coordinate }
        return try? GeoCoordinate(latitude: a.coordinate.latitude + (b.coordinate.latitude - a.coordinate.latitude) * fraction,
                                  longitude: a.coordinate.longitude + (b.coordinate.longitude - a.coordinate.longitude) * fraction)
    }

    /// The trip's route reads each stop as a position the owner set (`.humanPhotoPlace`): the analysis
    /// chains it with the photo positions of the same source and camera taken nearest in time, the
    /// road match passes through it, and a flight leaves from or reaches it. Its source path names the
    /// stop, never a photo, so nothing takes it for a photo's GPS.
    public static func routeObservations(_ stops: [TripPlaceStop], among points: [TrackObservation]) -> [TrackObservation] {
        let photos = points.filter(\.origin.isPhotoEvidence).sorted { $0.timestamp < $1.timestamp }
        return stops.filter(\.isActive).compactMap { stop in
            guard let coordinate = stop.coordinate else { return nil }
            let nearest = photos.min { abs($0.timestamp.timeIntervalSince(stop.time)) < abs($1.timestamp.timeIntervalSince(stop.time)) }
            let source = nearest?.sourceID ?? (try? PhotoEvidenceIdentifier.make("trip-place-stops:\(stop.tripID)")) ?? stop.tripID
            return TrackObservation(sourceID: source, segmentID: nearest?.segmentID ?? "placeStop", timestamp: stop.time,
                coordinate: coordinate, accuracyMeters: nil, origin: .humanPhotoPlace, sourcePath: Self.sourcePath(stop.id), id: stop.id)
        }
    }
    static func sourcePath(_ id: UUID) -> String { "placeStops/\(id.uuidString)/stop" }
}

extension TrackObservation {
    /// The 위치 this position stands for, when it is one (`TripPlaceStop.routeObservations`).
    public var placeStopID: UUID? {
        let fields = sourcePath.split(separator: "/", omittingEmptySubsequences: false)
        guard origin == .humanPhotoPlace, fields.count == 3, fields[0] == "placeStops", fields[2] == "stop" else { return nil }
        return UUID(uuidString: String(fields[1]))
    }
}
