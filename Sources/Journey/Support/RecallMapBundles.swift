import SwiftUI
import JourneyCore

/// A day's photo bundles as its itinerary last laid them out: the day map groups the day's photos the
/// same way, one icon per bundle that keeps to one place (`RecallPhotoClustering.bundleGroups`).
struct RecallItineraryBundles: Equatable {
    struct Bundle: Equatable {
        /// "owner:<block>" for a block of the owner's, "app:<first photo>" for the itinerary's own group.
        let id: String
        let photoIDs: [UUID]
        let cellID: UUID?
        /// The owner's choice of how the map shows the block; nil leaves it to the app.
        let placement: JournalCell.MapPlacement?
        /// The block's own title, when the owner gave it one.
        let title: String?
        var shape: RecallPhotoBundleShape.Shape? {
            switch placement {
            case .spread?: .spread
            case .at?: .collapsed
            case nil: nil
            }
        }
    }
    let tripRevisionID: UUID
    let bundles: [Bundle]
    /// The day's photos, their groups and times as the itinerary edits its blocks with them.
    let photoIDs: [UUID]
    let groups: [[UUID]]
    let times: [UUID: Date]
    var photoDay: JournalPhotoDay { JournalPhotoDay(photoIDs: photoIDs, groups: groups, times: times) }

    init(tripRevisionID: UUID, day: JournalPhotoDay, runs: [JournalPhotoRuns.Run], cells: [JournalCell]) {
        self.tripRevisionID = tripRevisionID
        photoIDs = day.photoIDs; groups = day.groups; times = day.times
        let byID = Dictionary(cells.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        bundles = runs.compactMap { run in
            guard let first = run.photoIDs.first else { return nil }
            let cell = run.cellID.flatMap { byID[$0] }
            let title = cell?.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return Bundle(id: run.cellID.map { "owner:\($0.uuidString)" } ?? "app:\(first.uuidString)", photoIDs: run.photoIDs,
                cellID: run.cellID, placement: cell?.mapPlacement, title: title?.isEmpty == false ? title : nil)
        }
    }

    var clustering: [RecallPhotoClustering.Bundle] {
        bundles.map { RecallPhotoClustering.Bundle(id: $0.id, photoIDs: $0.photoIDs, shape: $0.shape) }
    }
    /// The bundle a map group of these bundles was made from: the group's own id, or the id its parts
    /// are named under ("<bundle>:<first photo>").
    func bundle(forGroup id: String) -> Bundle? {
        bundles.first { id == $0.id || id.hasPrefix($0.id + ":") }
    }
}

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
