import Foundation

/// The owner's choice of the itinerary day a photo is shown in, when it is not the day its capture
/// time falls on. Each choice is a new record and the newest one counts; going back to the capture
/// day is recorded with no day. Nothing is written to the photo or its time.
public struct PhotoDayPlacement: Codable, Equatable, Sendable {
    public let tripID: UUID
    public let photoID: UUID
    /// The trip day (`TripRecallDay.id`) the owner put the photo in; nil for its capture day.
    public let dayID: String?
    public let decidedAt: Date
    public init(tripID: UUID, photoID: UUID, dayID: String?, decidedAt: Date) {
        self.tripID = tripID; self.photoID = photoID; self.dayID = dayID; self.decidedAt = decidedAt
    }
}

public enum PhotoDayPlacements {
    /// The newest choice of each photo of the trip, keeping only photos put in another day.
    public static func current(_ records: [PhotoDayPlacement], tripID: UUID) -> [UUID: String] {
        var latest: [UUID: PhotoDayPlacement] = [:]
        for record in records where record.tripID == tripID {
            if latest[record.photoID].map({ $0.decidedAt <= record.decidedAt }) ?? true { latest[record.photoID] = record }
        }
        return latest.compactMapValues(\.dayID)
    }

    /// Placements whose day the trip still has. A placement into a day the trip no longer covers falls
    /// back to the capture day, so a photo never disappears from the itinerary.
    public static func valid(_ placements: [UUID: String], days: [TripRecallDay]) -> [UUID: String] {
        let ids = Set(days.map(\.id))
        return placements.filter { ids.contains($0.value) }
    }

    /// Whether the itinerary shows a photo taken at `time` in `day`: the owner's day when there is one,
    /// its capture day otherwise. A photo without a time is in no day.
    public static func shows(photoID: UUID, time: Date?, in day: TripRecallDay, placements: [UUID: String]) -> Bool {
        guard let time else { return false }
        if let placed = placements[photoID] { return placed == day.id }
        return day.contains(time)
    }

    /// How many of `photos` the itinerary shows in each day, keyed by day id: the owner's day for a photo
    /// put in one the trip has, its capture day otherwise. Every day has an entry; a photo without a time
    /// or outside every day is not counted. One pass, a binary search per photo.
    public static func photoCounts<S: Sequence>(_ photos: S, days: [TripRecallDay], placements: [UUID: String]) -> [String: Int]
        where S.Element == TripPhotoMoment {
        guard !placements.isEmpty else { return TripRecallDay.photoCounts(times: photos.lazy.compactMap(\.time), days: days) }
        var counts = Dictionary(days.map { ($0.id, 0) }, uniquingKeysWith: { first, _ in first })
        for photo in photos {
            guard let time = photo.time else { continue }
            if let placed = placements[photo.id], counts[placed] != nil { counts[placed, default: 0] += 1 }
            else if let index = TripRecallDay.index(containing: time, in: days) { counts[days[index].id, default: 0] += 1 }
        }
        return counts
    }

    /// What dropping `photos` on `day` changes: photos taken that day go back to it (nil), others are put
    /// there. Photos already shown in that day, photos without a time and photos in `held` (those the
    /// owner put in a block of a day record, which only that record can give back) change nothing.
    public static func changes(moving photos: [TripPhotoMoment], to day: TripRecallDay, placements: [UUID: String],
                               held: Set<UUID> = []) -> [UUID: String?] {
        var result: [UUID: String?] = [:]
        for photo in photos where !held.contains(photo.id) {
            guard let time = photo.time, !shows(photoID: photo.id, time: time, in: day, placements: placements) else { continue }
            result[photo.id] = day.contains(time) ? .some(nil) : .some(day.id)
        }
        return result
    }
}

extension LibrarySession {
    /// The owner's current day placements of the trip's photos: photo → day id.
    public func photoDayPlacements(tripID: UUID) throws -> [UUID: String] {
        PhotoDayPlacements.current(try database.entities("photoDayPlacement", as: PhotoDayPlacement.self), tripID: tripID)
    }

    /// Records the owner's day for each photo (nil: back to its capture day), all or nothing, as decided
    /// at `decidedAt` (so quick successive choices keep their order however they reach the library).
    public func placePhotosInDays(_ changes: [UUID: String?], tripID: UUID, decidedAt: Date = Date()) throws {
        guard !changes.isEmpty else { return }
        guard let trip = try database.latestTripRevision(tripID: tripID)?.trip else {
            throw LibraryError.temporal(String(localized: "여행을 찾지 못했습니다."))
        }
        let members = Set(trip.photoIDs)
        guard changes.keys.allSatisfy(members.contains) else { throw LibraryError.temporal(String(localized: "이 여행의 사진이 아닙니다.")) }
        try database.execute("BEGIN IMMEDIATE")
        do {
            for (photoID, dayID) in changes.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                try database.insert(PhotoDayPlacement(tripID: tripID, photoID: photoID, dayID: dayID, decidedAt: decidedAt), id: UUID(), kind: "photoDayPlacement")
            }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
}
