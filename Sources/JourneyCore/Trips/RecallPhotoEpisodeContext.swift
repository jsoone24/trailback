import Foundation

/// A browsing association, never a new photo geotag, measured route or confirmed visit.
public struct RecallPhotoEpisodeContext: Identifiable, Equatable, Sendable {
    public enum Basis: String, Sendable {
        case reviewedVisit, reviewedMovement, timelineVisit, timelineMovement, stationVicinity, reviewedFerryWindow, reviewedExcursion
        /// A landmark the photos' positions and time suggest (`RecallLandmarkVisit`): a guess the owner can answer.
        case landmarkVisit
        /// A ticket's flight as the photos around it tell it (`PhotoFixFusion.ticketPhases`): the airport it left,
        /// the flight, the airport it came down at. Inferred; the owner's own places win.
        case ticketFlight
        public var isWaterRoute: Bool { self == .reviewedFerryWindow || self == .reviewedExcursion }
        public var isReviewed: Bool { self == .reviewedVisit || self == .reviewedMovement || isWaterRoute }
        public var isMovement: Bool { self == .reviewedMovement || self == .timelineMovement || isWaterRoute }
    }
    public let id: UUID
    public let sourceID: UUID
    public let reviewID: UUID?
    public let basis: Basis
    public let title: String
    public let start: Date
    public let end: Date
    public let coordinate: GeoCoordinate?
    public let radiusMeters: Double
    public let mode: TravelMode
    public let sourcePath: String
    public let reviewReason: String?
    /// `title` in the app's language, where the source keeps names in more than one language (a
    /// landmark's): the name in the reader's language, else the place's own (local) name.
    public let languageTitle: String?

    let memberPhotoIDs: Set<UUID>?

    init(id: UUID, sourceID: UUID, reviewID: UUID?, basis: Basis, title: String, start: Date, end: Date,
         coordinate: GeoCoordinate?, radiusMeters: Double, mode: TravelMode, sourcePath: String, reviewReason: String? = nil, memberPhotoIDs: Set<UUID>? = nil,
         languageTitle: String? = nil) {
        self.memberPhotoIDs = memberPhotoIDs; self.languageTitle = languageTitle
        self.id = id; self.sourceID = sourceID; self.reviewID = reviewID; self.basis = basis
        self.title = title; self.start = start; self.end = end; self.coordinate = coordinate
        self.radiusMeters = radiusMeters; self.mode = mode; self.sourcePath = sourcePath
        let note = reviewReason?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.reviewReason = note?.isEmpty == false ? note : nil
    }

    /// The name a place takes from these photos' context: its title, except for a move's, which names how it
    /// was travelled (a mode such as "비행기", or a timeline's movement) rather than where the photos are.
    /// Nil there: the place is named as other photos are, by their area or airport.
    public var placeTitle: String? { basis.isMovement ? nil : shownTitle }
    /// The line a photo group's heading takes from its context: `placeTitle`, or a water route's own name
    /// (a ferry or a sightseeing boat's route), which says what the photos show.
    public var groupTitle: String? { basis.isWaterRoute ? shownTitle : placeTitle }
    /// `title` in the app's language: the fallback names and the " · 추정" mark the app gives are kept and
    /// compared in Korean (the book drops them by these words), and only read in English.
    public var shownTitle: String {
        if let languageTitle { return languageTitle }
        guard AppLanguage.isEnglish else { return title }
        let mark = " · 추정", flight = " 비행" + mark
        if title.hasSuffix(flight) { return String(localized: "\(String(describing: title.dropLast(flight.count))) 비행 · 추정") }
        if title.hasSuffix(mark) { return String(localized: "\(String(describing: title.dropLast(mark.count))) · 추정") }
        return Self.fallbackTitles.contains(title) ? String(localized: String.LocalizationValue(title)) : title
    }
    private static let fallbackTitles: Set<String> = ["검토한 머문 곳", "검토한 이동 구간", "Timeline 이동 시간대의 사진"]

    /// `landmarks` are the trip's landmark visits (`LibrarySession.recallLandmarkVisits`).
    public static func sources(in workspace: TripWorkspace, reviews: [TripReviewRevision], reviewedMap: RecallMapWorkspace? = nil,
                               landmarks: RecallLandmarkVisitSet? = nil) throws -> [Self] {
        guard reviews.count <= 100_000, workspace.intervals.count <= 10_000 else { throw invalid() }
        let analysis = workspace.isAnalysisStale ? nil : workspace.analysis
        var latest: [UUID: TripReviewRevision] = [:]
        if let analysis {
            guard analysis.tripRevisionID == workspace.revision.id,
                  analysis.visits.count + analysis.movements.count <= 10_000 else { throw invalid() }
            for review in reviews where review.analysisID == analysis.id { latest[review.candidateID] = review }
        }
        var result: [Self] = []
        if let analysis {
            for visit in analysis.visits {
                guard let review = latest[visit.id], review.decision == .accepted else { continue }
                result.append(Self(id: visit.id, sourceID: visit.sourceID, reviewID: review.id, basis: .reviewedVisit,
                    title: title(review.title, fallback: "검토한 머문 곳"), start: visit.start, end: visit.end,
                    coordinate: visit.coordinate, radiusMeters: visit.radiusMeters, mode: .unknown, sourcePath: visit.method,
                    reviewReason: review.reason))
            }
            for movement in analysis.movements where movement.kind != .gap {
                guard let review = latest[movement.id], review.decision == .accepted else { continue }
                result.append(Self(id: movement.id, sourceID: movement.sourceID, reviewID: review.id, basis: .reviewedMovement,
                    title: title(review.title, fallback: "검토한 이동 구간"), start: movement.start, end: movement.end,
                    coordinate: nil, radiusMeters: 250, mode: review.mode, sourcePath: movement.method,
                    reviewReason: review.reason))
            }
        }
        if let analysis, !workspace.isHistorical, let reviewedMap,
           reviewedMap.tripRevisionID == workspace.revision.id, reviewedMap.analysisID == analysis.id {
            var seen = Set<UUID>()
            let excursions = reviewedMap.map.layers.filter { $0.kind == .reviewedHypothesis && $0.excursionRouteID != nil }
            if !excursions.isEmpty {
                let index = ExcursionPhotoIndex(workspace: workspace)
                for layer in excursions {
                    guard let id = layer.excursionRouteID, seen.insert(id).inserted,
                          let context = index.context(review: id, title: layer.title, start: layer.start, end: layer.end,
                                                      observations: layer.observationIDs, attribution: layer.attribution) else { continue }
                    result.append(context)
                }
            }
            for layer in reviewedMap.map.layers where layer.kind == .reviewedHypothesis && layer.transportMode == TravelMode.ferry.rawValue {
                guard let review = layer.ferryAnchorReviewID, let window = layer.ferryPhotoWindow,
                      seen.insert(review).inserted else { continue }
                result.append(window.context(reviewID: review, start: layer.start, end: layer.end, attribution: layer.attribution))
            }
        }
        for interval in workspace.intervals {
            let review = latest[interval.id]
            if review?.decision == .dismissed { continue }
            let accepted = review?.decision == .accepted
            let label = accepted ? title(review!.title, fallback: interval.label ?? "") : title(interval.label ?? "", fallback: "")
            guard !label.isEmpty || (interval.kind == .activity && !(interval.providerType ?? "").isEmpty) else { continue }
            result.append(Self(id: interval.id, sourceID: interval.sourceID, reviewID: accepted ? review?.id : nil,
                basis: interval.kind == .visit ? (accepted ? .reviewedVisit : .timelineVisit) : (accepted ? .reviewedMovement : .timelineMovement),
                title: label.isEmpty ? "Timeline 이동 시간대의 사진" : label, start: interval.start, end: interval.end,
                coordinate: interval.kind == .visit ? interval.startCoordinate : nil, radiusMeters: 250,
                mode: accepted ? review!.mode : .unknown, sourcePath: interval.sourcePath,
                reviewReason: accepted ? review?.reason : nil))
        }
        if let landmarks, !workspace.isHistorical, landmarks.tripID == workspace.revision.trip.id { result += landmarks.contexts }
        guard result.count <= 10_000 else { throw invalid() }
        for context in result { try context.validate() }
        return result
    }
    /// The itinerary's groups for each ticketed flight (`PhotoFixFusion.ticketPhases`): the photos at the
    /// airport it left, those aboard (`mode` flight), and those at the airport it came down at, each a group
    /// of its own however close in time. `airportName` names an airport by its code.
    public static func ticketFlights(_ flights: [PhotoFixFusion.TicketPhases], times: [UUID: Date],
                                     airportName: (String) -> String) -> [Self] {
        var result: [Self] = []
        for flight in flights {
            let ticket = flight.ticket
            let parts: [(PhotoFixFusion.TicketPhases.Phase, UInt8, String, GeoCoordinate?, TravelMode)] = [
                (.origin, 4, airportName(ticket.originCode) + " · 추정", ticket.origin, .unknown),
                (.aloft, 5, "\(airportName(ticket.originCode)) → \(airportName(ticket.destinationCode)) 비행 · 추정", nil, .flight),
                (.destination, 6, airportName(ticket.destinationCode) + " · 추정", ticket.destination, .unknown),
            ]
            for (phase, slot, title, coordinate, mode) in parts {
                let members = Set(flight.phases.filter { $0.value == phase }.keys)
                let moments = members.compactMap { times[$0] }
                guard let start = moments.min(), let end = moments.max() else { continue }
                result.append(Self(id: ticket.readingID(slot), sourceID: ticket.photoID, reviewID: nil, basis: .ticketFlight,
                    title: title, start: start, end: end, coordinate: coordinate, radiusMeters: 50_000, mode: mode,
                    sourcePath: "ticket:\(ticket.originCode)-\(ticket.destinationCode)", memberPhotoIDs: members))
            }
        }
        return result
    }

    func validate() throws {
        guard start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite, end >= start,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 8192,
              radiusMeters.isFinite, (0...50_000).contains(radiusMeters),
              basis.isReviewed == (reviewID != nil),
              reviewReason.map({ basis.isReviewed && $0.count <= 4000 }) ?? true else { throw Self.invalid() }
        if let coordinate { _ = try GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude) }
    }
    private static func title(_ text: String, fallback: String) -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? fallback.trimmingCharacters(in: .whitespacesAndNewlines) : value
    }
    private static func invalid() -> LibraryError { .temporal(String(localized: "사진 묶음의 장소·이동 단서가 유효하지 않습니다. 원래 사진은 유지됩니다.")) }
}
