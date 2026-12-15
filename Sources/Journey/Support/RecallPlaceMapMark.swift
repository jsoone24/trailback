import SwiftUI
import JourneyCore

/// A place on the map that is not a photo: a 위치 the owner put in (solid), or a 제안 행's place —
/// a guessed landmark or a suggested airport — drawn hollow and dashed until it is added.
struct RecallPlaceMapMark: Identifiable, Equatable {
    enum Role: Equatable { case stop(UUID), suggestion(RecallPlaceSuggestion), landmark(UUID) }
    let id: String
    let title: String
    let coordinate: GeoCoordinate
    let time: Date
    let systemImage: String
    let role: Role
    var isSuggestion: Bool { if case .suggestion = role { true } else { false } }

    /// The marks of the trip in `contains`: its stops, its added landmarks, and every suggestion.
    @MainActor static func marks(store: ArchiveStore, within contains: (Date) -> Bool) -> [Self] {
        let stops = store.placeStops.compactMap { stop -> Self? in
            guard contains(stop.time), let coordinate = stop.coordinate else { return nil }
            return .init(id: "stop:\(stop.id)", title: stop.title, coordinate: coordinate, time: stop.time,
                         systemImage: RecallPlaceStopRow.symbol(stop.kind), role: .stop(stop.id))
        }
        let landmarks = (store.recallLandmarkVisits?.visits ?? []).compactMap { visit -> Self? in
            guard visit.isConfirmed, contains(visit.start), let coordinate = visit.coordinate else { return nil }
            return .init(id: "landmark:\(visit.id)", title: visit.shownTitle, coordinate: coordinate, time: visit.start,
                         systemImage: "building.columns", role: .landmark(visit.id))
        }
        let suggestions = store.placeSuggestions(on: nil).compactMap { suggestion -> Self? in
            guard contains(suggestion.time), let coordinate = suggestion.coordinate else { return nil }
            return .init(id: "suggestion:\(suggestion.id)", title: suggestion.title, coordinate: coordinate, time: suggestion.time,
                         systemImage: suggestion.isLandmark ? "building.columns" : "airplane", role: .suggestion(suggestion))
        }
        return stops + landmarks + suggestions
    }
}
