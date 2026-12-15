import Foundation

extension LibrarySession {
    /// Explicit user-requested analysis input; does not invoke a model or alter photo originals.
    /// LibrarySession performs file/decoder work off the UI actor and retains scoped access through the read.
    public func prepareAIPhotoInput(photoID: UUID, tripID: UUID? = nil, mapPlaceCandidates:[PhotoMapPlaceReference]? = nil, imageSource: AIPhotoImageSource = .original) throws -> AIPhotoInput {
        let candidates = mapPlaceCandidates.flatMap { $0.isEmpty ? nil : $0.sorted { $0.id < $1.id } }
        if let candidates {
            guard candidates.count <= 20, Set(candidates.map(\.id)).count == candidates.count else { throw AIPhotoError.invalidContext }
            try verifyPhotoMapPlaceReferences(candidates)
        }
        let photo: PhotoRecord, digest: String, image: (data: Data, width: Int, height: Int)
        let previewDigest: String?
        switch imageSource {
        case .original:
            (photo, digest, image) = try verifiedAIPhotoImage(photoID: photoID)
            previewDigest = nil
        case .storedPreview:
            let saved = try retainedPreviewImage(photoID)
            (photo, digest, image, previewDigest) = (saved.photo, saved.originalDigest, saved.image, saved.previewDigest)
        }
        let temporal = try temporalSnapshot()
        let time = try CameraClock.resolve(photo.metadata, parameters: temporal.clockParameters(for: photoID))
        let reviewed = temporal.locationIsStale(for: photoID) ? nil : temporal.locationRevision(for: photoID)?.estimate
        let manual = temporal.locationRevision(for: photoID)?.manualAnchor
        let embedded = try photo.metadata.latitude.flatMap { latitude in try photo.metadata.longitude.map { try GeoCoordinate(latitude: latitude, longitude: $0) } }
        let basis: TripPhotoMoment.LocationBasis = manual != nil ? (manual?.isEstimate == true ? .reviewedEstimate : .humanAnchor) : (reviewed != nil ? .reviewedEstimate : (embedded != nil ? .embedded : .unknown))
        let workspace = try tripID.map { try tripWorkspace(tripID: $0) }
        if let workspace, !workspace.photos.contains(where: { $0.id == photoID }) { throw AIPhotoError.invalidContext }
        let trip = workspace.map { AIPhotoContext.Trip(id: $0.revision.trip.id, revisionID: $0.revision.id, title: $0.revision.trip.title,
            start: $0.revision.trip.start, end: $0.revision.trip.end, timeZoneID: $0.revision.trip.timeZoneID) }
        var neighbors: [AIPhotoContext.Neighbor] = [], points: [AIPhotoContext.Observation] = []
        if let workspace, let targetTime = time.corrected {
            let near = workspace.photos.filter { $0.id != photoID && $0.time.map { abs($0.timeIntervalSince(targetTime)) <= 600 } == true }
                .sorted { a, b in
                    let da = abs((a.time ?? .distantFuture).timeIntervalSince(targetTime)), db = abs((b.time ?? .distantFuture).timeIntervalSince(targetTime))
                    return da == db ? a.id.uuidString < b.id.uuidString : da < db
                }
            neighbors = near.prefix(6).map { AIPhotoContext.Neighbor(photoID: $0.id, correctedTime: $0.time, coordinate: $0.coordinate, locationBasis: $0.locationBasis) }
            let nearbyPoints = workspace.observations.filter { !$0.origin.isPhotoEvidence && abs($0.timestamp.timeIntervalSince(targetTime)) <= 600 }
                .sorted { a, b in
                    let da = abs(a.timestamp.timeIntervalSince(targetTime)), db = abs(b.timestamp.timeIntervalSince(targetTime))
                    return da == db ? a.id.uuidString < b.id.uuidString : da < db
                }
            points = nearbyPoints.prefix(32).map { AIPhotoContext.Observation(id: $0.id, sourceID: $0.sourceID,
                segmentSHA256: AIContentDigest.sha256(Data($0.segmentID.utf8)), timestamp: $0.timestamp, coordinate: $0.coordinate, accuracyMeters: $0.accuracyMeters, origin: $0.origin) }
        }
        var context = AIPhotoContext(version: previewDigest != nil ? "photo-context-v4-stored-preview" : candidates != nil ? "photo-context-v3-map-places" : (manual == nil ? "photo-context-v1" : "photo-context-v2-human-anchor"), photoID: photoID, originalSHA256: digest,
            imageSHA256: AIContentDigest.sha256(image.data), imageWidth: image.width, imageHeight: image.height,
            recordedTime: photo.metadata.capturedAt, recordedUTCOffset: photo.metadata.timezoneOffset, correctedTime: time.corrected, timeBasis: time.timeBasis,
            clockRevisionID: temporal.clockRevision(for: photoID)?.id, locationRevisionID: temporal.locationRevision(for: photoID)?.id,
            coordinate: manual != nil ? manual?.coordinate : (reviewed?.coordinate ?? embedded), locationBasis: basis, trip: trip, nearbyPhotos: neighbors, observations: points,
            limits: [previewDigest == nil ? "Image resized to at most 1536 px; small text/details may be unreadable." : "Stored preview only, at most 640 px. Original not reverified; small details may be unreadable.",
                "Nearby photos/observations use a bounded time window; proximity does not prove a visit or route.",
                "Embedded/reported coordinates and reviewed estimates retain their original evidence basis; model interpretations remain hypotheses."] +
                (manual == nil ? [] : ["Manual place anchor is a person's association, not sensor GPS or proof of a visit; a name without coordinates must stay spatially unknown."]))
        context.storedPreviewSHA256 = previewDigest
        context.manualAnchor = manual
        context.mapPlaceCandidates = candidates
        guard try context.canonicalData().count <= 64 * 1024 else { throw AIPhotoError.invalidContext }
        return try AIPhotoInput(imageJPEG: image.data, context: context)
    }
    /// Original digest is from import; only the bounded retained JPEG is read here.
    func retainedPreviewImage(_ id: UUID) throws -> (photo: PhotoRecord, originalDigest: String,
        image: (data: Data, width: Int, height: Int), previewDigest: String) {
        guard let photo = try database.photo(id: id),
              let digest = photo.contentDigest, digest.utf8.count == 64, digest.allSatisfy(\.isHexDigit),
              let bytes = boundedRetainedPhotoPreview(id), validRetainedPhotoPreview(bytes, decode: false)
        else { throw AIPhotoError.previewUnavailable }
        return (photo, digest, try AIPhotoImage.derive(from: bytes), AIContentDigest.sha256(bytes))
    }
    func verifiedAIPhotoImage(photoID: UUID) throws -> (PhotoRecord, String, (data: Data, width: Int, height: Int)) {
        guard let photo = try database.photo(id: photoID),
              let source = try database.sources().first(where: { $0.id == photo.sourceID }),
              let access = try resolve(source) else { throw AIPhotoError.photoUnavailable }
        defer { withExtendedLifetime(access) {} }
        let original = try SafePath.resolve(photo.relativePath, under: access.url)
        guard FileManager.default.isReadableFile(atPath: original.path) else { throw AIPhotoError.photoUnavailable }
        guard try FileFingerprint.read(original) == photo.fingerprint else { throw AIPhotoError.changedOriginal }
        guard photo.fingerprint.bytes <= 512 * 1024 * 1024 else { throw AIPhotoError.invalidImage }
        let digest = try FileDigest.sha256(of: original)
        guard photo.contentDigest == nil || photo.contentDigest == digest else { throw AIPhotoError.changedOriginal }
        let image = try AIPhotoImage.derive(from: original)
        guard try FileFingerprint.read(original) == photo.fingerprint, try FileDigest.sha256(of: original) == digest else { throw AIPhotoError.changedOriginal }
        return (photo, digest, image)
    }
}
