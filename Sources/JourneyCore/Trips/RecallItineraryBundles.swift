import Foundation

/// A day's photo bundles as its itinerary last laid them out: the day map groups the day's photos the
/// same way, one icon per bundle that keeps to one place (`RecallPhotoClustering.bundleGroups`).
public struct RecallItineraryBundles: Equatable {
    public struct Bundle: Equatable {
        /// "owner:<block>" for a block of the owner's, "app:<first photo>" for the itinerary's own group.
        public let id: String
        public let photoIDs: [UUID]
        public let cellID: UUID?
        /// The owner's choice of how the map shows the block; nil leaves it to the app.
        public let placement: JournalCell.MapPlacement?
        /// The block's own title, when the owner gave it one.
        public let title: String?
        public init(id: String, photoIDs: [UUID], cellID: UUID?, placement: JournalCell.MapPlacement?, title: String?) {
            self.id = id; self.photoIDs = photoIDs; self.cellID = cellID; self.placement = placement; self.title = title
        }
        public var shape: RecallPhotoBundleShape.Shape? {
            switch placement {
            case .spread?: .spread
            case .at?: .collapsed
            case nil: nil
            }
        }
    }
    public let tripRevisionID: UUID
    public let bundles: [Bundle]
    /// The day's photos, their groups and times as the itinerary edits its blocks with them.
    public let photoIDs: [UUID]
    public let groups: [[UUID]]
    public let times: [UUID: Date]
    public var photoDay: JournalPhotoDay { JournalPhotoDay(photoIDs: photoIDs, groups: groups, times: times) }

    public init(tripRevisionID: UUID, day: JournalPhotoDay, runs: [JournalPhotoRuns.Run], cells: [JournalCell]) {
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

    public var clustering: [RecallPhotoClustering.Bundle] {
        bundles.map { RecallPhotoClustering.Bundle(id: $0.id, photoIDs: $0.photoIDs, shape: $0.shape) }
    }
    /// The bundle a map group of these bundles was made from: the group's own id, or the id its parts
    /// are named under ("<bundle>:<first photo>").
    public func bundle(forGroup id: String) -> Bundle? {
        bundles.first { id == $0.id || id.hasPrefix($0.id + ":") }
    }
}
