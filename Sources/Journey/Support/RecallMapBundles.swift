import SwiftUI
import JourneyCore

/// What every day's itinerary published, by day (`TripRecallDay.id`).
@MainActor @Observable final class RecallMapBundleBoard {
    private(set) var days: [String: RecallItineraryBundles] = [:]
    func publish(_ bundles: RecallItineraryBundles?, day: String) {
        guard days[day] != bundles else { return }
        days[day] = bundles
    }
}

/// The photo the map's hover list is on: the map rings its dot, so the owner sees where it was taken.
@MainActor @Observable final class RecallMapPhotoFocus {
    private(set) var photoID: UUID?
    func focus(_ id: UUID?) { if photoID != id { photoID = id } }
}
