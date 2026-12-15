import Foundation

/// What the owner decided about a photo whose position the app moved or set aside.
/// The app's estimate is the default and needs no record; only a different decision is kept.
public struct PhotoPlacementChoice: Codable, Identifiable, Equatable, Sendable {
    public enum Choice: String, Codable, Sendable {
        /// Trust the photo's own recorded position: it is not moved and it shapes the route,
        /// even when it looks impossible next to the photos around it.
        case recorded
        /// The app's estimate (the default). Recorded when the owner goes back to it.
        case estimate
        /// The owner confirmed the app's estimate: the photo is placed there as a decided place,
        /// shapes the route at that position, and no longer asks for a decision.
        case confirmed
        /// A photo left off the route as taken somewhere unreachable, which the owner chose not to see:
        /// it stays in the trip and in the library, hidden from the itinerary and the map until shown again.
        case hidden
    }
    public var id: UUID { photoID }
    public let tripID: UUID
    public let photoID: UUID
    public let choice: Choice
    public let decidedAt: Date
}

/// The owner's per-photo placement decisions as trip analysis reads them.
public struct PhotoPlacementDecisions: Equatable, Sendable {
    public var trusted: Set<UUID>
    public var confirmed: Set<UUID>
    /// Photos in the trip's 임시 보관함 (`PhotoTrayHold`): no place of theirs is route evidence.
    public var held: Set<UUID>
    public init(trusted: Set<UUID> = [], confirmed: Set<UUID> = [], held: Set<UUID> = []) {
        self.trusted = trusted; self.confirmed = confirmed; self.held = held
    }
}

extension LibrarySession {
    public func photoPlacementChoices(tripID: UUID) throws -> [UUID: PhotoPlacementChoice.Choice] {
        var latest: [UUID: PhotoPlacementChoice] = [:]
        for choice in try database.entities("photoPlacementChoice", as: PhotoPlacementChoice.self) where choice.tripID == tripID {
            if latest[choice.photoID].map({ $0.decidedAt <= choice.decidedAt }) ?? true { latest[choice.photoID] = choice }
        }
        return latest.mapValues(\.choice)
    }

    /// The photos whose recorded position the owner trusts, those whose estimate the owner confirmed, and
    /// those held in the 임시 보관함.
    /// Read inside trip analysis so the decisions shape the route; nothing is written to the originals.
    func photoPlacementDecisions(tripID: UUID) throws -> PhotoPlacementDecisions {
        let choices = try photoPlacementChoices(tripID: tripID)
        return .init(trusted: Set(choices.filter { $0.value == .recorded }.keys),
            confirmed: Set(choices.filter { $0.value == .confirmed }.keys), held: Set(try trayPhotoIDs(tripID: tripID)))
    }

    /// Records a decision; `nil` goes back to the app's estimate. Each decision is a new record, so
    /// the previous one can be restored by deciding again.
    public func choosePhotoPlacement(tripID: UUID, photoID: UUID, choice: PhotoPlacementChoice.Choice?) throws {
        guard let trip = try database.latestTripRevision(tripID: tripID)?.trip,
              trip.photoIDs.contains(photoID) else { throw LibraryError.temporal(String(localized: "이 여행의 사진이 아닙니다.")) }
        let record = PhotoPlacementChoice(tripID: tripID, photoID: photoID, choice: choice ?? .estimate, decidedAt: Date())
        try database.insert(record, id: UUID(), kind: "photoPlacementChoice")
    }
}
