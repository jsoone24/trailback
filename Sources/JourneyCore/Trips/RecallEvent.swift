import Foundation

/// One entry of a day's itinerary before it is laid out in rows: a group of photos taken at one place
/// (`RecallPhotoEpisode`), or a time zone change. The Mac app's itinerary (`RecallDayTimelineView`) and
/// `trailbackd`'s `day.itinerary` read the same entries.
public struct RecallEvent: Identifiable, Sendable {
    public enum Content: Sendable { case photos([TripPhotoMoment], RecallPhotoEpisode?), timeZone(TripTimeZoneTransition) }
    public let sourceID: UUID
    public var id: String {
        if case .timeZone(let transition) = content { return "zone:" + transition.id }
        return owner.map { "block:" + $0.uuidString } ?? sourceID.uuidString
    }
    public let start: Date
    public let end: Date
    public let content: Content
    /// The owner's photo block these photos are, when they are one (see `JournalPhotoRuns`).
    public var owner: UUID? = nil

    public init(sourceID: UUID, start: Date, end: Date, content: Content, owner: UUID? = nil) {
        self.sourceID = sourceID; self.start = start; self.end = end; self.content = content; self.owner = owner
    }

    public var isTimeZoneTransition: Bool {
        if case .timeZone = content { return true }
        return false
    }
    public var isPhotos: Bool {
        if case .photos = content { return true }
        return false
    }
    /// The place the group is a chapter of: a reviewed visit, a station's vicinity, a landmark, or a
    /// place the owner named.
    public var placeChapter: (id: String, title: String)? {
        guard case .photos(_, let episode) = content, let episode else { return nil }
        if let context = episode.context, context.basis == .reviewedVisit || context.basis == .stationVicinity || context.basis == .landmarkVisit {
            return (context.id.uuidString, context.shownTitle)
        }
        if let name = episode.placeName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (episode.id.uuidString, name)
        }
        return nil
    }
    public var photoContextID: UUID? {
        if case .photos(_, let episode) = content { episode?.context?.id } else { nil }
    }
    /// The entry's symbol name (SF Symbols): a time zone, an owner's block, a ticket's flight or photos.
    public var symbol: String {
        switch content {
        case .timeZone: "globe"
        case .photos(_, let episode): owner != nil ? "photo.stack" : episode?.context?.basis == .ticketFlight && episode?.context?.mode == .flight ? "airplane" : "photo"
        }
    }
    /// By time; a time zone change before photos taken at the same moment.
    public static func inDayOrder(_ first: Self, _ second: Self) -> Bool {
        if first.start != second.start { return first.start < second.start }
        if first.isTimeZoneTransition != second.isTimeZoneTransition { return first.isTimeZoneTransition }
        return first.id < second.id
    }
    public static func photographs(_ photos: [TripPhotoMoment], episode: RecallPhotoEpisode? = nil) -> Self {
        Self(sourceID: photos[0].id, start: photos[0].time!, end: photos.last!.time!, content: .photos(photos, episode))
    }
}

/// How a day's itinerary entries are made from the trip, the same on every screen.
public enum RecallDayEvents {
    /// The photos the itinerary shows in `day`: those taken that day, less those the owner put in another,
    /// plus those put in this one (`PhotoDayPlacements`), less those set aside (`leaving`).
    public static func dayPhotos(_ photos: [TripPhotoMoment], day: TripRecallDay, placements: [UUID: String], leaving: Set<UUID> = []) -> [TripPhotoMoment] {
        if placements.isEmpty { return photos.filter { $0.time.map(day.contains) == true && !leaving.contains($0.id) } }
        return photos.filter { PhotoDayPlacements.shows(photoID: $0.id, time: $0.time, in: day, placements: placements) && !leaving.contains($0.id) }
    }

    /// `photos` less those hidden as off the route, in time order (no time last, then by id).
    public static func shown(_ photos: [TripPhotoMoment], hidden: Set<UUID>) -> [TripPhotoMoment] {
        photos.filter { !hidden.contains($0.id) }.sorted {
            $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture)
        }
    }

    /// Where the itinerary stands a photo: the app's estimate when it moved the recorded position, otherwise the photo's own.
    public static func shownCoordinate(of moment: TripPhotoMoment, estimates: [UUID: GeoCoordinate]) -> GeoCoordinate? {
        guard moment.locationBasis == .embedded, moment.coordinate != nil, let estimate = estimates[moment.id] else { return moment.coordinate }
        return estimate
    }

    /// Where the app placed a photo with no recorded position from the photos before and after it; nil on a
    /// flight's line (its ticket's groups hold it) and for one it could not place.
    public static func neighbourPlacement(of moment: TripPhotoMoment, placements: TripPhotoPlacements) -> GeoCoordinate? {
        guard moment.coordinate == nil, moment.manualAnchor == nil, !placements.impossible.contains(moment.id),
              !placements.flown.contains(moment.id) else { return nil }
        return placements.estimates[moment.id]
    }

    /// The photos placed somewhere other than their own position, where they group.
    public static func placed(_ shown: [TripPhotoMoment], placements: TripPhotoPlacements) -> [UUID: GeoCoordinate] {
        shown.reduce(into: [UUID: GeoCoordinate]()) { placed, moment in
            if let at = shownCoordinate(of: moment, estimates: placements.estimates) ?? neighbourPlacement(of: moment, placements: placements),
               at != moment.coordinate { placed[moment.id] = at }
        }
    }

    /// A day's entries: its time zone changes and its photos grouped by place (`RecallPhotoEpisodes`), at
    /// the places the map shows them (`placed`), and the photos the owner moved here from another day apart.
    /// A warning when the groups could not be made and every photo stands alone.
    public static func grouped(_ shown: [TripPhotoMoment], placed: [UUID: GeoCoordinate], day: TripRecallDay, workspace: TripWorkspace,
                               reviews: [TripReviewRevision], reviewedMap: RecallMapWorkspace?, landmarks: RecallLandmarkVisitSet?,
                               ticketFlights: [PhotoFixFusion.TicketPhases], airportName: (String) -> String) -> (items: [RecallEvent], warning: String?) {
        // Photos the owner moved here from another day stand apart, before or after the day's own by
        // their time, grouped among themselves.
        let photos = shown.filter { $0.time.map(day.contains) == true }
        let movedHere = shown.filter { $0.time.map(day.contains) == false }
        var result: [RecallEvent] = []
        result += day.transitions.compactMap { transition in
            transition.observationIDs.first.map { RecallEvent(sourceID: $0, start: transition.time, end: transition.time, content: .timeZone(transition)) }
        }
        var warning: String?
        do {
            var contexts = try RecallPhotoEpisodeContext.sources(in: workspace, reviews: reviews, reviewedMap: reviewedMap, landmarks: landmarks)
            // A ticket's flight: the airport it left, the flight, the airport it came down at, each its own group.
            if !ticketFlights.isEmpty {
                let times = Dictionary(photos.compactMap { photo in photo.time.map { (photo.id, $0) } }, uniquingKeysWith: { first, _ in first })
                contexts += RecallPhotoEpisodeContext.ticketFlights(ticketFlights, times: times, airportName: airportName)
            }
            // Grouped at the places the map shows; each group still holds the photos as recorded.
            let original = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let grouped = photos.map { moment in
                placed[moment.id].map { TripPhotoMoment(photoID: moment.photoID, time: moment.time, coordinate: $0, locationBasis: moment.locationBasis,
                    clockRevisionID: moment.clockRevisionID, locationRevisionID: moment.locationRevisionID, manualAnchor: moment.manualAnchor) } ?? moment
            }
            let fromNeighbours = Set(photos.filter { $0.coordinate == nil && placed[$0.id] != nil }.map(\.id))
            let episodes = try RecallPhotoEpisodes.groups(
                grouped, timeZoneID: workspace.revision.trip.timeZoneID, contexts: contexts, days: [day], placed: fromNeighbours)
            result += episodes.map { episode in .photographs(episode.photos.map { original[$0.id] ?? $0 }, episode: episode) }
            if !movedHere.isEmpty {
                result += try RecallPhotoEpisodes.groups(movedHere, timeZoneID: workspace.revision.trip.timeZoneID).map { .photographs($0.photos, episode: $0) }
            }
        } catch {
            // Keep every photograph reachable even if grouping cannot be validated.
            result += (photos + movedHere).map { .photographs([$0]) }
            warning = String(localized: "위치별 묶음을 만들지 못해 사진을 한 장씩 표시합니다. \(String(describing: error.localizedDescription))")
        }
        return (result.sorted(by: RecallEvent.inDayOrder), warning)
    }
}
