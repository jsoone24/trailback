import SwiftUI
import JourneyCore

/// One item of the itinerary that is a place, not photos: a 위치 the owner put in, or an airport the app
/// suggests (a landmark's suggestion stands where its photos' heading would).
enum RecallPlaceItem: Identifiable, Equatable {
    case stop(TripPlaceStop)
    case suggestion(RecallPlaceSuggestion)
    var id: String {
        switch self {
        case .stop(let stop): "stop:\(stop.id.uuidString)"
        case .suggestion(let suggestion): "suggestion:\(suggestion.id)"
        }
    }
    var time: Date {
        switch self {
        case .stop(let stop): stop.time
        case .suggestion(let suggestion): suggestion.time
        }
    }

    /// The items of the trip in `interval`, in time order: its stops and airport suggestions.
    @MainActor static func items(in interval: DateInterval, store: ArchiveStore) -> [Self] {
        let stops = store.placeStops.filter { interval.contains($0.time) }.map(Self.stop)
        let airports = store.airportSuggestions.filter { interval.contains($0.time) }.map(Self.suggestion)
        return (stops + airports).sorted { $0.time != $1.time ? $0.time < $1.time : $0.id < $1.id }
    }

    /// `items` in the gaps between rows that start at `starts` (in order): gap 0 before the first row,
    /// gap k after row k-1, the last after the last row. An item at a row's start goes before it.
    static func slots(_ items: [Self], rowStarts starts: [Date]) -> [Int: [Self]] {
        Dictionary(grouping: items) { item in starts.firstIndex { item.time <= $0 } ?? starts.count }
    }
}
