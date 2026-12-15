import Foundation

/// What taking a photo folder out of the library did. The original files are never touched.
public struct PhotoFolderRemoval: Equatable, Sendable {
    public let sourceID: UUID
    public let removedPhotoCount: Int
    /// Trips that lost photos and have a new revision without them.
    public let changedTripIDs: [UUID]
    /// Day records rewritten without the folder's photos.
    public let journalRemovals: [JournalPhotoRemoval]
    /// The copy of the library made just before, kept at least 14 days.
    public let copy: URL
}

extension LibrarySession {
    /// Deletes a trip from the library's list. The trip gets one last revision marked as removed, as every
    /// change to a trip is a new revision: its day records, routes and the owner's choices stay in the
    /// library behind it and are no longer shown. Photos stay in the library, and the originals are not
    /// touched. A copy of the library is made first; without one nothing is deleted.
    /// Returns the copy.
    @discardableResult public func deleteTrip(tripID: UUID, now: Date = Date()) throws -> URL {
        guard try tripSnapshot().trips.contains(where: { $0.trip.id == tripID }) else { throw LibraryError.temporal(String(localized: "보관함에서 여행을 찾을 수 없습니다.")) }
        let copy = try copyBeforeRemoval("trip deletion", now: now)
        try database.execute("BEGIN IMMEDIATE")
        do {
            guard let current = try tripSnapshot().trips.first(where: { $0.trip.id == tripID }) else { throw LibraryError.temporal(String(localized: "보관함에서 여행을 찾을 수 없습니다.")) }
            var removal = TripRevision(id: UUID(), trip: current.trip, createdAt: now, supersedesID: current.id)
            removal.removedAt = now
            try database.insert(removal, id: removal.id, kind: "tripRevision")
            // Older versions would show the trip again: they no longer open this library.
            try database.markCurrentFormat()
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return copy
    }

    /// Takes a photo folder out of the library: its photos leave the library, every trip and every day
    /// record, their previews in the library are deleted, and the folder is no longer looked at. The photo
    /// files in the folder are not opened, moved or changed. Folder and photo records are rows the library
    /// rewrites in place (not revisions), so they are deleted; the copy made first keeps them, and without
    /// a copy nothing is removed. Everything but the previews changes in one transaction.
    @discardableResult public func removeSource(sourceID: UUID, now: Date = Date()) throws -> PhotoFolderRemoval {
        guard try database.source(id: sourceID) != nil else { throw LibraryError.invalidLibrary(String(localized: "보관함에서 사진 폴더를 찾을 수 없습니다.")) }
        let copy = try copyBeforeRemoval("photo folder removal", now: now)
        let removedPhotoIDs: Set<UUID>, changedTrips: [UUID], journals: [JournalPhotoRemoval]
        try database.execute("BEGIN IMMEDIATE")
        do {
            guard try database.source(id: sourceID) != nil else { throw LibraryError.invalidLibrary(String(localized: "보관함에서 사진 폴더를 찾을 수 없습니다.")) }
            // Read by folder id, not decoded payloads: a photo whose record cannot be read leaves with its folder too.
            let ids = try database.photoIDs(sourceID: sourceID)
            var changed: [UUID] = []
            for revision in try tripSnapshot().trips where !ids.isDisjoint(with: revision.trip.photoIDs) {
                let trip = revision.trip
                let kept = TravelTrip(id: trip.id, title: trip.title, start: trip.start, end: trip.end, timeZoneID: trip.timeZoneID,
                    photoIDs: trip.photoIDs.filter { !ids.contains($0) }, evidenceSourceIDs: trip.evidenceSourceIDs)
                let next = TripRevision(id: UUID(), trip: kept, createdAt: now, supersedesID: revision.id)
                try database.insert(next, id: next.id, kind: "tripRevision")
                changed.append(trip.id)
            }
            journals = try removingPhotosFromJournals(ids, tripID: nil)
            // The folder's waiting list of new photos goes with it; an unreadable list is left alone.
            for queue in (try? database.entities("photoArrivalQueue", as: PhotoArrivalQueue.self)) ?? [] where queue.sourceID == sourceID {
                try database.execute("DELETE FROM entities WHERE id=? AND kind=?", [.text(queue.id.uuidString), .text("photoArrivalQueue")])
            }
            // The local model's kept readings of these photos and its unanswered requests go with them,
            // so Settings no longer counts photos that are not in the library.
            let list = String(decoding: try JSONEncoder().encode(ids.map(\.uuidString)), as: UTF8.self)
            try database.execute("DELETE FROM entities WHERE kind='photoScene' AND id IN (SELECT value FROM json_each(?))", [.text(list)])
            try database.execute("""
                DELETE FROM entities WHERE kind=? AND json_valid(CAST(payload AS TEXT))
                  AND json_extract(CAST(payload AS TEXT),'$.photoID') IN (SELECT value FROM json_each(?))
                """, [.text(Self.aiRequestOutcomeKind), .text(list)])
            try database.execute("DELETE FROM photos WHERE source_id=?", [.text(sourceID.uuidString)])
            try database.execute("DELETE FROM sources WHERE id=?", [.text(sourceID.uuidString)])
            try database.execute("COMMIT")
            removedPhotoIDs = ids; changedTrips = changed
        } catch { try? database.execute("ROLLBACK"); throw error }
        // Previews are the library's own files. One that cannot be deleted only takes room.
        for id in removedPhotoIDs {
            try? FileManager.default.removeItem(at: thumbnailURL(id)); try? FileManager.default.removeItem(at: receivedPhotoURL(id))
        }
        previewWorkspaceCache = nil; tripRoutingCache = nil; forgetRoutingReads()
        return PhotoFolderRemoval(sourceID: sourceID, removedPhotoCount: removedPhotoIDs.count, changedTripIDs: changedTrips,
            journalRemovals: journals, copy: copy)
    }

    /// A fresh copy before the owner removes something, outside the automatic rotation and kept at
    /// least `ArchiveSnapshots.removalKeptAge`; a copy from this very moment already is one.
    /// Throws when none can be made (for instance with the disk short of room).
    private func copyBeforeRemoval(_ reason: String, now: Date) throws -> URL {
        if let latest = ArchiveSnapshots.removalCopies(in: snapshotsURL).last, abs(now.timeIntervalSince(latest.date)) < 1 { return latest.url }
        guard let copy = ArchiveSnapshots.take(database, folder: snapshotsURL, now: now, unlessNewerThan: 0, reason: reason, beforeRemoval: true) else {
            throw LibraryError.invalidLibrary(String(localized: "보관함 사본을 만들지 못해 아무것도 지우지 않았습니다. 디스크 여유 공간을 확인한 뒤 다시 시도하세요."))
        }
        return copy
    }
}
