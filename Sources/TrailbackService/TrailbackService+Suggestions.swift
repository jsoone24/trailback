import Foundation
import JourneyCore

/// 제안 행 (`ArchiveStore+PlaceStops`): the landmarks the photos were taken at and the airports the trip's flights left from or reached,
/// offered to the owner to add to the itinerary or turn down.
extension TrailbackService {
    func suggestionList(tripID: UUID, day dayID: String?) async throws -> [RecallPlaceSuggestion] {
        let trip = try await loadTrip(tripID, reloading: false)
        guard !trip.workspace.isHistorical else { return [] }
        let day = try dayID.map { try self.day($0, of: trip) }
        let revisions = try await openSession().tripPlaceStopRevisions(tripID: tripID)
        let answered = TripPlaceStop.answeredSuggestionKeys(revisions)
        var all = RecallPlaceSuggestions.landmarks(trip.landmarks)
        if let catalog = trip.airportCatalog {
            let away = trip.placements.impossible
            var points: [RecallConnectorBuilder.Point] = []
            for photo in trip.workspace.photos {
                guard let time = photo.time, let coordinate = trip.shownCoordinate(of: photo), !coordinate.isNullIsland, !away.contains(photo.id) else { continue }
                points.append(RecallConnectorBuilder.Point(time: time, coordinate: coordinate, pinned: photo.locationBasis == .humanAnchor))
            }
            for stop in TripPlaceStop.current(revisions) {
                if let coordinate = stop.coordinate { points.append(RecallConnectorBuilder.Point(time: stop.time, coordinate: coordinate, pinned: true)) }
            }
            all += RecallPlaceSuggestions.airportsAndFlights(points: points, catalog: catalog, flights: trip.flights,
                infersFlights: !trip.workspace.unusedModes.contains(.flight), grounded: trip.workspace.flightlessDays,
                answered: answered, tickets: trip.placements.ticketFlights).suggestions
        }
        return all.filter { day?.contains($0.time) ?? true }.sorted { $0.time != $1.time ? $0.time < $1.time : $0.id < $1.id }
    }

    func suggestions(_ input: SuggestionsParams) async throws -> SuggestionsResult {
        let trip = try await loadTrip(input.tripID, reloading: false)
        let fallback = trip.presentation.workspace.revision.trip.timeZoneID
        let list = try await suggestionList(tripID: input.tripID, day: input.day)
        return SuggestionsResult(tripID: input.tripID, suggestions: list.map { item in
            let zone = trip.days.first { $0.contains(item.time) }?.timeZoneID(at: item.time, fallback: fallback) ?? fallback
            var departure: Bool? = nil
            if case .airport(_, let leaves) = item.kind { departure = leaves }
            return SuggestionInfo(id: item.id, kind: item.isLandmark ? "landmark" : "airport", title: item.title,
                                  latitude: item.latitude, longitude: item.longitude, time: item.time,
                                  localTime: (item.isLandmark ? "" : "≈") + Self.clock(item.time, zone: zone),
                                  photoIDs: item.photoIDs, departure: departure)
        })
    }

    private func airportRevision(_ item: RecallPlaceSuggestion, tripID: UUID, existing: [TripPlaceStop], dismissed: Bool) -> TripPlaceStop? {
        guard case .airport(let airportID, _) = item.kind, let coordinate = item.coordinate else { return nil }
        let id = TripPlaceStop.id(forSuggestion: item.id)
        if let old = existing.first(where: { $0.id == id }) {
            return dismissed ? old.revised(state: .dismissed)
                : old.revised(name: item.title, coordinate: coordinate, time: item.time, timeIsEstimate: true, state: .active)
        }
        return TripPlaceStop(id: id, tripID: tripID, name: item.title, coordinate: coordinate, time: item.time, timeIsEstimate: true,
                             kind: .airportTerminal, source: .airport(id: airportID), suggestionKey: item.id, state: dismissed ? .dismissed : .active)
    }

    /// [+ 일정에 추가] / [×]: a landmark is confirmed or rejected; an airport becomes a 위치 at its estimated time, or is not offered again.
    func answerSuggestion(_ input: SuggestionAnswerParams, accept: Bool) async throws -> EditResult {
        let list = try await suggestionList(tripID: input.tripID, day: nil)
        guard let item = list.first(where: { $0.id == input.id }) else {
            throw ServiceError(kind: "gone", message: String(localized: "그사이 제안이 바뀌어 이 제안을 찾지 못했습니다."))
        }
        switch item.kind {
        case .landmark(let visitID):
            let trip = try await loadTrip(input.tripID, reloading: false)
            guard let visit = trip.landmarks?.visit(visitID) else { throw ServiceError.notFound("Landmark visit \(visitID)") }
            return try await giveLandmarkAnswer(tripID: input.tripID, seen: visit, decision: accept ? .confirmed : .rejected,
                                                name: accept ? String(localized: "명소 추가") : String(localized: "추천 지우기"))
        case .airport:
            let existing = TripPlaceStop.latest(try await openSession().tripPlaceStopRevisions(tripID: input.tripID))
            guard let revision = airportRevision(item, tripID: input.tripID, existing: existing, dismissed: !accept) else {
                throw ServiceError.invalidParams("The suggestion has no place")
            }
            return try await commitPlaceStops(tripID: input.tripID, revisions: [revision],
                before: Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) }),
                name: accept ? String(localized: "제안 추가") : String(localized: "제안 지우기"))
        }
    }

    /// 모두 추가: the day's airport suggestions in one undo step, then its landmarks one by one (the undo token is the last step's).
    func acceptAllSuggestions(_ input: SuggestionAllParams) async throws -> EditResult {
        let list = try await suggestionList(tripID: input.tripID, day: input.day)
        let existing = TripPlaceStop.latest(try await openSession().tripPlaceStopRevisions(tripID: input.tripID))
        let airports = list.compactMap { airportRevision($0, tripID: input.tripID, existing: existing, dismissed: false) }
        var result = EditResult(status: String(localized: "추가할 제안이 없습니다"), undoToken: nil)
        if !airports.isEmpty {
            result = try await commitPlaceStops(tripID: input.tripID, revisions: airports,
                before: Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) }), name: String(localized: "제안 모두 추가"))
        }
        for item in list where item.isLandmark {
            result = try await answerSuggestion(SuggestionAnswerParams(tripID: input.tripID, id: item.id), accept: true)
        }
        return result
    }
}
