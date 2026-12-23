import Foundation

/// One row of a day's itinerary: its entries, and the place heading it starts (nil while it continues
/// the place of the row above). The Mac app's itinerary and `trailbackd` lay out the same rows.
public struct RecallReadingRow: Identifiable, Sendable {
    public var events: [RecallEvent]
    public let placeHeading: String?
    public let airport: AirportPlace?
    /// The place the row is at, carried on from the row above while it continues that place.
    public var placeID: String? = nil
    /// The own (local) name of the place the heading names, read after it where it is another name.
    public var placeOriginal: String? = nil

    public init(events: [RecallEvent], placeHeading: String?, airport: AirportPlace?, placeID: String? = nil, placeOriginal: String? = nil) {
        self.events = events; self.placeHeading = placeHeading; self.airport = airport; self.placeID = placeID; self.placeOriginal = placeOriginal
    }

    public var id: String { events[0].id }
    public var start: Date { events.map(\.start).min() ?? .distantPast }
    public var end: Date { events.map(\.end).max() ?? .distantPast }
    /// The first photo of a photo-group row: the anchor a block inserted before this row goes in front of.
    public var firstPhotoID: UUID? {
        guard case .photos(let photos, _) = events.first?.content else { return nil }
        return photos.first?.id
    }
    public var photoCount: Int {
        events.reduce(0) { count, event in if case .photos(let photos, _) = event.content { count + photos.count } else { count } }
    }
    public func contains(_ photoID: UUID) -> Bool {
        events.contains { if case .photos(let photos, _) = $0.content { photos.contains { $0.id == photoID } } else { false } }
    }
}

/// How a day's entries become its rows and how a row's place is named, the same on every screen
/// (the Mac app's `RecallDayTimelineView.readingRows`, `placeTitle`, `placeOriginal`).
public struct RecallReadingRows {
    /// The trip's airport chapters and the airports its photos' positions name (`RecallTripAirports`).
    public var airports: RecallTripAirports
    /// The names the place data gave the trip's spots (`LibrarySession.offlinePlaceNames`).
    public var areaNames: [String: OfflinePlaceNameSet.Entry]
    /// Where the app stands photos it placed (`TripPhotoPlacements.estimates`).
    public var estimates: [UUID: GeoCoordinate]
    /// Photos from somewhere the traveller could not have been (`TripPhotoPlacements.impossible`).
    public var impossible: Set<UUID>
    /// The photos the app placed on a flight's line (`TripPhotoPlacements.flown`).
    public var onFlightPath: Set<UUID>
    /// The trip's landmark visits, with the owner's answers.
    public var landmarks: RecallLandmarkVisitSet?

    public init(airports: RecallTripAirports, areaNames: [String: OfflinePlaceNameSet.Entry], estimates: [UUID: GeoCoordinate],
                impossible: Set<UUID>, onFlightPath: Set<UUID>, landmarks: RecallLandmarkVisitSet?) {
        self.airports = airports; self.areaNames = areaNames; self.estimates = estimates; self.impossible = impossible
        self.onFlightPath = onFlightPath; self.landmarks = landmarks
    }

    /// Where the itinerary stands a photo (`RecallDayEvents.shownCoordinate`).
    func shownCoordinate(of moment: TripPhotoMoment) -> GeoCoordinate? { RecallDayEvents.shownCoordinate(of: moment, estimates: estimates) }
    /// Where the app placed a photo with no recorded position from the photos before and after it.
    func neighbourPlacement(of moment: TripPhotoMoment) -> GeoCoordinate? {
        guard moment.coordinate == nil, moment.manualAnchor == nil, !impossible.contains(moment.id), !onFlightPath.contains(moment.id) else { return nil }
        return estimates[moment.id]
    }
    /// Where a group of photos is, for its area's name: its first recorded position, else the first one placed
    /// from the photos before and after.
    public func groupCoordinate(_ photos: [TripPhotoMoment]) -> GeoCoordinate? {
        photos.lazy.compactMap(shownCoordinate).first ?? photos.lazy.compactMap(neighbourPlacement).first
    }
    /// The airport a group of photos is at (`RecallTripAirports.airport(of:)`).
    public func airport(_ event: RecallEvent) -> AirportPlace? {
        guard case .photos(let photos, _) = event.content else { return nil }
        // A photo the app stands elsewhere (moved, or left off the route) is not where its recorded position says.
        let moved = Set(photos.lazy.filter { impossible.contains($0.id) || shownCoordinate(of: $0) != $0.coordinate }.map(\.id))
        return airports.airport(of: event, moved: moved)
    }
    /// The landmark visit a group is, when the app recognised one.
    public func landmark(_ context: RecallPhotoEpisodeContext?) -> RecallLandmarkVisit? {
        guard let context, context.basis == .landmarkVisit else { return nil }
        return landmarks?.visit(context.id)
    }

    /// The spot's name in the app's language (`OfflinePlaceNameSet.areaName`).
    public func areaName(at coordinate: GeoCoordinate?) -> String? {
        coordinate.flatMap { OfflinePlaceNameSet.areaName(areaNames[OfflinePlaceNameSet.key($0)]) }
    }
    /// The spot's own (local) name (`OfflinePlaceNameSet.areaOriginal`).
    public func areaOriginal(at coordinate: GeoCoordinate?) -> String? {
        coordinate.flatMap { OfflinePlaceNameSet.areaOriginal(areaNames[OfflinePlaceNameSet.key($0)]) }
    }

    /// One row per entry, each starting a place heading where its place differs from the row above's.
    public func rows(_ events: [RecallEvent]) -> [RecallReadingRow] {
        var rows: [RecallReadingRow] = []
        var previousPlace: String?
        for event in events {
            // Groups at one airport are one place, whichever chapter each is in.
            let at = airport(event)
            let place = event.placeChapter ?? at.map { (id: RecallAirportChapter.placeID($0), title: String(localized: "\(String(describing: $0.displayName)) 주변")) } ?? areaChapter(event)
            let heading = place?.id == previousPlace ? nil : place?.title
            let airportHead = place?.id == previousPlace ? nil : at
            if let place { previousPlace = place.id }
            else if case .photos(let photos, _) = event.content, let previousPlace,
                    photos.allSatisfy({ airports.brackets[$0.id].map { RecallAirportChapter.placeID($0.airport) } == previousPlace }) {
                // Show the unlocated photos in order without repeating the surrounding chapter title.
            } else { previousPlace = nil }
            rows.append(RecallReadingRow(events: [event], placeHeading: heading, airport: airportHead, placeID: previousPlace,
                                         placeOriginal: heading == nil ? nil : placeOriginal(event, at: at)))
        }
        return rows
    }

    /// The area nearby photos were taken in, as a place their groups share: "X 주변", never a venue the
    /// app claims was visited. Adjacent groups in one area are one place. Nil for other photos, and while
    /// the area has no name.
    public func areaChapter(_ event: RecallEvent) -> (id: String, title: String)? {
        guard case .photos(let photos, let episode) = event.content, episode?.kind == .nearbyPhotos,
              let name = areaName(at: groupCoordinate(photos)) else { return nil }
        return ("area:" + name, String(localized: "\(String(describing: name)) 주변"))
    }

    /// The name of a row's place, for its group: a chapter's, an airport's, the owner's, the area's, or 비행 중.
    public func placeTitle(_ row: RecallReadingRow) -> String? {
        guard let event = row.events.first, case .photos(let photos, let episode) = event.content else { return nil }
        if let place = event.placeChapter { return place.title }
        if let at = airport(event) { return at.displayName }
        switch episode?.kind {
        // A move's context names its mode, not a place: its photos are named by their area, as nearby photos are.
        case .context: return episode?.context?.placeTitle ?? areaName(at: groupCoordinate(photos))
        case .humanPlace: return episode?.placeName
        case .nearbyPhotos: return areaName(at: groupCoordinate(photos))
        case .unlocated, nil: return Self.inTheAirTitle(episode: episode?.kind, photoIDs: photos.map(\.id), onFlightPath: onFlightPath)
        }
    }

    /// The own (local) name of the place `placeTitle` names for a group of photos, read after it where it
    /// is another name: a landmark's, an airport's or the photos' area's, as the place store has it. A name
    /// the owner gave or reviewed, a station's, and photos no place names have none. `at` is the event's airport.
    public func placeOriginal(_ event: RecallEvent, at: AirportPlace?) -> String? {
        guard case .photos(let photos, let episode) = event.content else { return nil }
        if let place = event.placeChapter { return landmark(episode?.context)?.names.original(beside: place.title) }
        if let at { return at.originalName }
        switch episode?.kind {
        case .context where episode?.context?.placeTitle != nil: return nil
        case .context, .nearbyPhotos: return areaOriginal(at: groupCoordinate(photos))
        case .humanPlace, .unlocated, nil: return nil
        }
    }

    /// "비행 중" for a group of photos with no place that were all taken on a flight's line.
    public static func inTheAirTitle(episode: RecallPhotoEpisode.Kind?, photoIDs: [UUID], onFlightPath: Set<UUID>) -> String? {
        guard episode == .unlocated, !photoIDs.isEmpty, photoIDs.allSatisfy(onFlightPath.contains) else { return nil }
        return String(localized: "비행 중")
    }
}
