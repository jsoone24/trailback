import Foundation

/// Where the app stands each photo of a trip, for every screen alike: a recorded position that disagrees
/// with the photos around it is moved to the estimate, a photo from somewhere the traveller could not have
/// gone and come back from in time is left off the route, and a photo with no position of its own is
/// placed between the ones around it (on a flight's line when it was taken in the air).
///
/// The Mac app's map and itinerary read these, and so does `trailbackd` for the Windows screen. It is
/// pure: the reads it needs (the owner's choices, the flight evidence, the tray, the shared photos) are
/// made first and handed in.
public struct TripPhotoPlacements: Equatable, Sendable {
    /// The app's estimate for each photo it placed or moved.
    public var estimates: [UUID: GeoCoordinate] = [:]
    /// Photos placed on a flight's line.
    public var flown: Set<UUID> = []
    /// Photos taken somewhere the traveller could not have gone and come back from in time.
    public var impossible: Set<UUID> = []
    /// The tickets' flights as the photos around them tell them.
    public var ticketFlights: [PhotoFixFusion.TicketPhases] = []

    public init() {}

    /// - Parameters:
    ///   - moments: the trip's photos (`TripWorkspace.photos`).
    ///   - records: each library photo's metadata, by photo.
    ///   - trusted: photos whose recorded position the owner chose to keep.
    ///   - held: photos in the 임시 보관함, which are no evidence.
    ///   - shared: received photos placed by the traveller's own photos of the same scene.
    ///   - modes: what the owner and the photos say about flying (`PhotoFixFusion.FlightModes`).
    public static func compute(moments: [TripPhotoMoment], records: [UUID: PhotoMetadata], trusted: Set<UUID>, held: Set<UUID>,
                               shared: [UUID: SharedPhotoRecovery.Estimate], modes flightModes: PhotoFixFusion.FlightModes) async -> Self {
        // The readings set aside (below) and the first placements read the same photos and nothing of
        // each other: both at once.
        async let setAside = Set(PhotoFixFusion.unplacedPhotos(moments, trusted: trusted) { records[$0] }.map(\.id))
        let first = held.isEmpty ? PhotoFixFusion.anchoredPlacements(moments, trusted: trusted, modes: flightModes) { records[$0] }
            : PhotoFixFusion.anchoredPlacements(moments, trusted: trusted, unreachable: held, modes: flightModes) { records[$0] }
        var estimates = first.mapValues(\.coordinate)
        var flown = Set(first.filter(\.value.onFlightPath).keys)
        // The place of the same image wins; a scene's area only fills a photo nothing else placed.
        for (id, estimate) in shared {
            guard let coordinate = estimate.coordinate, estimate.rule == .sameImage || estimates[id] == nil else { continue }
            estimates[id] = coordinate
            flown.remove(id)
        }
        // Photos taken somewhere the traveller could not have gone and come back from in time.
        // And every photo of a device such a jump shows was elsewhere, taken far from the traveller's (PhotoFixFusion.unreachable).
        // A reading set aside is judged where the app places it, as the route's evidence does
        // (PhotoGPSEvidence); one it cannot place is no witness either. The owner's are kept.
        let unplaced = await setAside
        let pinned = trusted.union(moments.filter { $0.locationBasis == .humanAnchor }.map(\.id)).subtracting(held)
        let located = moments.compactMap { photo -> PhotoFixFusion.Fix? in
            guard let time = photo.time, let coordinate = photo.coordinate, !coordinate.isNullIsland, estimates[photo.id] == nil,
                  !unplaced.contains(photo.id), !held.contains(photo.id) else { return nil }
            return .init(id: photo.id, time: time, coordinate: coordinate, camera: records[photo.id]?.camera ?? "")
        }
        var away = PhotoFixFusion.unreachable(located, pinned: pinned).subtracting(pinned)
        // An estimate is not made from one of those (nor from a held photo): the map places it the
        // same way (RecallTripMapView).
        if !away.isEmpty {
            func overrides(_ id: UUID) -> Bool { shared[id].map { $0.rule == .sameImage && $0.coordinate != nil } ?? false }
            var again = PhotoFixFusion.anchoredPlacements(moments, trusted: trusted, unreachable: away.union(held), modes: flightModes, metadata: { records[$0] })
            // A recorded position set aside whose estimate cannot be made without those stands
            // nowhere, as on the route: not at the place it was set aside from.
            let recorded = Set(moments.filter { $0.locationBasis == .embedded && $0.coordinate != nil }.map(\.id))
            let lost = Set(first.keys.filter { again[$0] == nil && !overrides($0) && recorded.contains($0) })
            if !lost.isEmpty {
                away.formUnion(lost)
                again = PhotoFixFusion.anchoredPlacements(moments, trusted: trusted, unreachable: away.union(held), modes: flightModes, metadata: { records[$0] })
            }
            // And a flight such a photo cut in two is one again: its photos taken in the air stand on it.
            let flights = again.filter { $0.value.onFlightPath && first[$0.key] == nil }.keys
            for id in Set(first.keys).union(flights) where again[id] != first[id] && !overrides(id) {
                estimates[id] = again[id]?.coordinate
                if again[id]?.onFlightPath == true { flown.insert(id) } else { flown.remove(id) }
            }
        }
        // The tickets' flights as the photos around them tell them: when each came down, and which photos
        // were taken before, aboard and after (the itinerary groups them so).
        var result = Self()
        result.estimates = estimates
        result.flown = flown
        result.impossible = away
        result.ticketFlights = PhotoFixFusion.ticketPhases(moments, unreachable: away.union(held), modes: flightModes) { records[$0] }
        return result
    }

    /// The tickets, each landing when the photos say its flight came down.
    public func landed(_ tickets: [FlightTicketLeg]) -> [FlightTicketLeg] {
        let landings = Dictionary(ticketFlights.map { ($0.ticket, $0.landed) }, uniquingKeysWith: { first, _ in first })
        return tickets.map { ticket -> FlightTicketLeg in var ticket = ticket; ticket.landing = landings[ticket]; return ticket }
    }

    /// Where the itinerary and the map stand a photo: the estimate when it moved the recorded position,
    /// otherwise the photo's own.
    public func shownCoordinate(of moment: TripPhotoMoment) -> GeoCoordinate? {
        guard moment.locationBasis == .embedded, moment.coordinate != nil, let estimate = estimates[moment.id] else { return moment.coordinate }
        return estimate
    }

    /// Where a trip's moments stand without a measured position, for the zone their local time is in
    /// (`TripTravelChronology.build(inferred:)`): photos the app placed (not those on a flight line), photos
    /// the owner pinned, a ticket's airports.
    public static func inferredPlaces(photos: [TripPhotoMoment], estimates: [UUID: GeoCoordinate], flown: Set<UUID>,
                                      ticketFlights: [PhotoFixFusion.TicketPhases]) -> [TripTravelChronology.InferredPlace] {
        var places: [TripTravelChronology.InferredPlace] = []
        for photo in photos {
            guard let time = photo.time else { continue }
            if let placed = estimates[photo.id], !flown.contains(photo.id), !placed.isNullIsland {
                places.append(.init(id: photo.id, time: time, coordinate: placed))
            } else if photo.locationBasis == .humanAnchor, let pinned = photo.coordinate, !pinned.isNullIsland {
                places.append(.init(id: photo.id, time: time, coordinate: pinned))
            }
        }
        for flight in ticketFlights {
            places.append(.init(id: flight.ticket.readingID(0), time: flight.tookOff, coordinate: flight.ticket.origin))
            places.append(.init(id: flight.ticket.readingID(1), time: flight.landed, coordinate: flight.ticket.destination))
        }
        return places.sorted { $0.time != $1.time ? $0.time < $1.time : $0.id.uuidString < $1.id.uuidString }
    }

    /// `inferredPlaces` of these placements.
    public func inferredPlaces(photos: [TripPhotoMoment]) -> [TripTravelChronology.InferredPlace] {
        Self.inferredPlaces(photos: photos, estimates: estimates, flown: flown, ticketFlights: ticketFlights)
    }
}
