import Foundation

/// A sequence of recorded photo locations near one catalog reference point.
public struct RecallAirportChapter: Identifiable, Equatable, Sendable {
    public struct Capture: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let time: Date
        public let distanceMeters: Double
    }
    public var id: UUID { captures[0].id }
    public let airport: AirportPlace
    public let captures: [Capture]
    /// No coordinates are assigned to these photos. The neighboring photos, not
    /// the unlocated photo, are the geographic evidence.
    public let bracketedPhotoIDs: [UUID]
    public let borderingCaptures: [UUID: [Capture]]

    /// Use consecutive timed photos only. Never assign a geographic place to a missing
    /// coordinate, carry a heading across a different day, or override someone's place.
    public static func index(photos: [TripPhotoMoment], days: [TripRecallDay], catalog: AirportCatalog,
                             excluding: Set<UUID> = []) throws -> [UUID: Self] {
        let days = days.sorted { $0.interval.start < $1.interval.start }
        var ordered: [(photo: TripPhotoMoment, time: Date)] = photos.compactMap { photo in
            guard let time = photo.time else { return nil }
            return (photo, time)
        }
        ordered.sort { a, b in
            if a.time == b.time { return a.photo.id.uuidString < b.photo.id.uuidString }
            return a.time < b.time
        }
        var index: [UUID: Self] = [:], run: [Capture] = [], airport: AirportPlace?
        var pending: [(id: UUID, time: Date)] = [], bracketed: [UUID] = [], borders: [UUID: [Capture]] = [:], lastCoordinate: GeoCoordinate?
        var day = 0, lastZone: String?
        func finish() {
            if let airport, let first = run.first, let last = run.last, last.time.timeIntervalSince(first.time) >= 60 {
                let chapter = Self(airport: airport, captures: run, bracketedPhotoIDs: bracketed, borderingCaptures: borders)
                for capture in run { index[capture.id] = chapter }
            }
            run = []; airport = nil; pending = []; bracketed = []; borders = [:]; lastCoordinate = nil
        }
        for (photo, time) in ordered {
            try Task.checkCancellation()
            while day < days.count && time >= days[day].interval.end { finish(); day += 1 }
            guard day < days.count else { break }
            let zone = days[day].timeZoneID(at: time, fallback: "")
            if zone != lastZone { finish(); lastZone = zone }
            guard days[day].contains(time), !excluding.contains(photo.id), photo.manualAnchor == nil else { finish(); continue }
            if photo.locationBasis == .unknown, photo.coordinate == nil {
                if !run.isEmpty { pending.append((photo.id, time)) }
                continue
            }
            guard photo.locationBasis == .embedded, let coordinate = photo.coordinate else { finish(); continue }
            let matches = try catalog.nearby(coordinate, radius: 4_000, limit: 2)
            guard let nearest = AirportCatalog.unambiguous(matches) else { finish(); continue }
            if airport?.id != nearest.airport.id || run.last.map({ time.timeIntervalSince($0.time) >= RecallPhotoEpisodes.maximumGapSeconds }) == true { finish() }
            let current = Capture(id: photo.id, time: time, distanceMeters: nearest.distanceMeters)
            if let last = run.last, let lastCoordinate, !pending.isEmpty,
               time.timeIntervalSince(last.time) <= 3600, GeoMath.distance(lastCoordinate, coordinate) <= 500 {
                for photo in pending where last.time < photo.time && photo.time < time {
                    bracketed.append(photo.id)
                    borders[photo.id] = [last, current]
                }
            }
            pending = []; lastCoordinate = coordinate
            airport = nearest.airport
            run.append(current)
        }
        finish()
        return index
    }
}

/// The airport a group of photos is named by in the itinerary: where its photos were taken, by their own
/// positions. A name only: no photo is placed by it, and it is no chapter, so photos `index` leaves out (a
/// repeated position, say) still read as the airport they were taken at.
extension RecallAirportChapter {
    /// How far from its reference point a photo outside any chapter is still at an airport known by that point alone.
    public static let locatedReach = 1_500.0
    /// The airport each photo was taken at: its embedded position inside one airport's footprint, or within
    /// `locatedReach` of the reference point of one without, unambiguously (`AirportCatalog.unambiguous`),
    /// with no place the owner set. Photos without one are not in it.
    public static func locatedAirports(photos: [TripPhotoMoment], catalog: AirportCatalog,
                                       excluding: Set<UUID> = []) throws -> [UUID: AirportPlace] {
        var located: [UUID: AirportPlace] = [:]
        for photo in photos where !excluding.contains(photo.id) && photo.manualAnchor == nil && photo.locationBasis == .embedded {
            try Task.checkCancellation()
            guard let coordinate = photo.coordinate,
                  let nearest = AirportCatalog.unambiguous(try catalog.nearby(coordinate, radius: 4_000, limit: 2)),
                  nearest.airport.footprint != nil ? nearest.withinFootprint : nearest.distanceMeters <= locatedReach else { continue }
            located[photo.id] = nearest.airport
        }
        return located
    }
    /// The one airport every located photo of a group of nearby photos was taken at (`locatedAirports`); a
    /// photo without a position names nothing and does not count. Nil for any other kind of group (a move's
    /// context is not at an airport), when none is located, or when one was taken elsewhere or `moved`
    /// (the app stands it somewhere other than its recorded position).
    public static func airport(of photos: [TripPhotoMoment], kind: RecallPhotoEpisode.Kind? = .nearbyPhotos,
                               located: [UUID: AirportPlace], moved: Set<UUID> = []) -> AirportPlace? {
        guard kind == .nearbyPhotos else { return nil }
        var airport: AirportPlace?
        for photo in photos where !(photo.locationBasis == .unknown && photo.coordinate == nil) {
            guard !moved.contains(photo.id), let at = located[photo.id], airport.map({ $0.id == at.id }) ?? true else { return nil }
            airport = at
        }
        return airport
    }
    /// The place the itinerary's groups at one airport share, whichever chapter each is in.
    public static func placeID(_ airport: AirportPlace) -> String { placePrefix + airport.id }
    public static let placePrefix = "airport:"
}
