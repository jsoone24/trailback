import Foundation

extension LibrarySession {
    /// Uses catalog metadata and saved clock corrections only; never reads original files or changes membership.
    public func tripPhotoAdditions(tripID: UUID) throws -> TripPhotoAdditionPreview {
        try tripPhotoAdditionTransaction(write: false) { try readTripPhotoAdditions(tripID) }
    }

    /// Revalidates selected additions under a write lock and appends a revision without removing existing members.
    @discardableResult public func addPhotosToTrip(tripID: UUID, expectedRevisionID: UUID, photoIDs: Set<UUID>) throws -> TripRevision {
        try Task.checkCancellation()
        return try tripPhotoAdditionTransaction(write: true) {
            let preview = try readTripPhotoAdditions(tripID)
            guard preview.revision.id == expectedRevisionID else {
                throw TripPhotoAdditionError.tripChanged
            }
            guard !photoIDs.isEmpty, photoIDs.isSubset(of: Set(preview.candidates.map(\.photoID))) else {
                throw TripPhotoAdditionError.selectionChanged
            }
            try Task.checkCancellation()
            let trip = preview.revision.trip
            return try saveTrip(id: trip.id, title: trip.title, start: trip.start, end: trip.end, timeZoneID: trip.timeZoneID,
                photoIDs: Array(Set(trip.photoIDs).union(photoIDs)), evidenceSourceIDs: trip.evidenceSourceIDs)
        }
    }

    /// Newly arrived photos whose known time falls inside an open trip's period join that trip,
    /// unless another trip already holds them. Returns nil when nothing joined.
    @discardableResult public func joinArrivedPhotos(_ arrived: Set<UUID>, toTrip tripID: UUID) throws -> TripRevision? {
        guard !arrived.isEmpty else { return nil }
        return try tripPhotoAdditionTransaction(write: true) {
            let preview = try readTripPhotoAdditions(tripID)
            let elsewhere = Set(try currentTrips().filter { $0.trip.id != tripID }.flatMap(\.trip.photoIDs))
            let joining = Set(preview.candidates.map(\.photoID)).intersection(arrived).subtracting(elsewhere)
            guard !joining.isEmpty else { return nil }
            let trip = preview.revision.trip
            return try saveTrip(id: trip.id, title: trip.title, start: trip.start, end: trip.end, timeZoneID: trip.timeZoneID,
                photoIDs: Array(Set(trip.photoIDs).union(joining)), evidenceSourceIDs: trip.evidenceSourceIDs)
        }
    }

    private func readTripPhotoAdditions(_ id: UUID) throws -> TripPhotoAdditionPreview {
        guard let revision = try currentTrip(id: id) else {
            throw TripPhotoAdditionError.tripNotFound
        }
        return try Self.photoAdditionPreview(revision, photos: database.photos(), temporal: temporalSnapshot())
    }

    /// Reuse the catalog already opened by the folder watcher; same rules as the write check.
    public func tripPhotoAdditions(tripID: UUID, in snapshot: LibrarySnapshot) throws -> TripPhotoAdditionPreview {
        guard snapshot.manifest.id == manifest.id, let revision = snapshot.trips.trips.first(where: { $0.trip.id == tripID }) else {
            throw TripPhotoAdditionError.tripNotFound
        }
        return try Self.photoAdditionPreview(revision, photos: snapshot.photos, temporal: snapshot.temporal)
    }

    private static func photoAdditionPreview(_ revision: TripRevision, photos: [PhotoRecord], temporal: TemporalSnapshot) throws -> TripPhotoAdditionPreview {
        let trip = revision.trip, members = Set(trip.photoIDs)
        let corrections = Dictionary(temporal.clockRevisions.map { ($0.photoID, $0) }, uniquingKeysWith: { _, last in last })
        // Each photo is checked on its own: in runs of photos, all runs at once; the candidates are sorted after.
        let run = max(256, photos.count / (RoutingTuning.workers * 4) + 1)
        var candidates = try ParallelWork.orderedMap(Array(stride(from: 0, to: photos.count, by: run))) { first -> [TripPhotoAdditionCandidate] in
            try Task.checkCancellation()
            return photos[first..<min(first + run, photos.count)].compactMap { photo in
                guard !members.contains(photo.id),
                      let resolution = try? CameraClock.resolve(photo.metadata, parameters: corrections[photo.id]?.parameters),
                      let time = resolution.corrected, time.timeIntervalSince1970.isFinite,
                      time >= trip.start, time <= trip.end else { return nil }
                return TripPhotoAdditionCandidate(photoID: photo.id, time: time, timeBasis: resolution.timeBasis)
            }
        }.flatMap { $0 }
        candidates.sort { $0.time == $1.time ? $0.photoID.uuidString < $1.photoID.uuidString : $0.time < $1.time }
        return TripPhotoAdditionPreview(revision: revision, candidates: candidates)
    }

    private func tripPhotoAdditionTransaction<T>(write: Bool, _ operation: () throws -> T) throws -> T {
        try database.execute(write ? "BEGIN IMMEDIATE" : "BEGIN DEFERRED")
        do { let value = try operation(); try database.execute("COMMIT"); return value }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
}
