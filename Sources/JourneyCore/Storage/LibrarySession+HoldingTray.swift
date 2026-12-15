import Foundation

/// A photo put in a trip's 임시 보관함 (holding tray), or taken out of it. Each change is a new record of
/// its own kind; the newest record of a photo says whether it is held. A held photo stays in the trip,
/// the library and the itinerary (as a faint placeholder), but its place shapes no route until it is
/// taken out again: what it says about where the traveller was is set aside, not deleted.
public struct PhotoTrayHold: Codable, Equatable, Sendable {
    public let tripID: UUID
    public let photoID: UUID
    public let held: Bool
    public let decidedAt: Date
    public init(tripID: UUID, photoID: UUID, held: Bool, decidedAt: Date = Date()) {
        self.tripID = tripID; self.photoID = photoID; self.held = held; self.decidedAt = decidedAt
    }

    /// The photos held now, in the order they were put in (oldest first): the newest record of each wins.
    public static func held(_ records: [PhotoTrayHold]) -> [UUID] {
        var latest: [UUID: PhotoTrayHold] = [:]
        for record in records where latest[record.photoID].map({ $0.decidedAt <= record.decidedAt }) ?? true {
            latest[record.photoID] = record
        }
        return latest.values.filter(\.held)
            .sorted { ($0.decidedAt, $0.photoID.uuidString) < ($1.decidedAt, $1.photoID.uuidString) }
            .map(\.photoID)
    }
}

extension LibrarySession {
    static let trayHoldKind = "photoTrayHold"

    /// The trip's photos in its 임시 보관함, in the order they were put in.
    public func trayPhotoIDs(tripID: UUID) throws -> [UUID] {
        let members = Set(try currentTrip(id: tripID)?.trip.photoIDs ?? [])
        let records = try database.entities(Self.trayHoldKind, as: PhotoTrayHold.self).filter { $0.tripID == tripID }
        return PhotoTrayHold.held(records).filter(members.contains)
    }

    /// Puts photos of the trip in its 임시 보관함 (`held`) or takes them out, in one write. The library is
    /// copied first when it has never held a photo there: this kind is new to it. The trip's route leaves
    /// a held photo out from its next calculation on (`photoPlacementDecisions`).
    @discardableResult public func setTrayHold(tripID: UUID, photoIDs: [UUID], held: Bool, now: Date = Date()) throws -> [UUID] {
        guard !photoIDs.isEmpty else { return try trayPhotoIDs(tripID: tripID) }
        guard let trip = try currentTrip(id: tripID)?.trip, Set(photoIDs).isSubset(of: Set(trip.photoIDs)) else {
            throw LibraryError.temporal(String(localized: "이 여행의 사진만 임시 보관함에 넣을 수 있습니다."))
        }
        if try database.scalar("SELECT EXISTS(SELECT 1 FROM entities WHERE kind=?)", [.text(Self.trayHoldKind)]) != "1" {
            snapshotBeforeAutomaticRewrite("first photo held in the tray")
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            // A microsecond apart, so photos put in together keep the order they were given in.
            for (index, id) in photoIDs.enumerated() {
                let record = PhotoTrayHold(tripID: tripID, photoID: id, held: held, decidedAt: now.addingTimeInterval(Double(index) * 1e-6))
                try database.insert(record, id: UUID(), kind: Self.trayHoldKind)
            }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return try trayPhotoIDs(tripID: tripID)
    }
}
