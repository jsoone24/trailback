import Foundation

extension LibrarySession {
    /// Bounded metadata/cache reads only. No source folder resolution, Vision execution, policy write or receipt.
    public func preparePhotoSimilarity(photoID: UUID, referenceIDs: Set<UUID>, timeZoneID: String) async throws -> PhotoSimilarityInput {
        try Task.checkCancellation()
        _ = try checkedPhotoSimilarityPolicy()
        guard TimeZone(identifier:timeZoneID) != nil, !referenceIDs.contains(photoID), referenceIDs.count <= PhotoSimilarityScope.maximumReferences else { throw AIPhotoError.invalidContext }
        let configuration = try NativePhotoSimilarityConfiguration.current()
        let facts = try photoSimilarityFacts(ids:referenceIDs.union([photoID]))
        guard let targetFacts = facts[photoID], let targetBytes = boundedRetainedPhotoPreview(photoID),validRetainedPhotoPreview(targetBytes,decode:true) else { throw AIPhotoError.invalidContext }
        let target = targetFacts.reference(previewSHA256:AIContentDigest.sha256(targetBytes))
        var references: [PhotoSimilarityReference] = [], unavailable: [UUID] = [], uninformative: [UUID] = []
        for (offset,id) in referenceIDs.sorted(by:{$0.uuidString < $1.uuidString}).enumerated() {
            if offset.isMultiple(of:32) { await Task.yield() }
            try Task.checkCancellation()
            guard let fact = facts[id] else { throw AIPhotoError.invalidContext }
            guard fact.time != nil || fact.coordinate != nil || fact.placeName != nil else { uninformative.append(id); continue }
            guard let data = boundedRetainedPhotoPreview(id), validRetainedPhotoPreview(data,decode:false) else { unavailable.append(id); continue }
            references.append(fact.reference(previewSHA256:AIContentDigest.sha256(data)))
        }
        _ = try checkedPhotoSimilarityPolicy()
        // Metadata may have changed while preparation yielded; bind the complete requested set.
        guard try photoSimilarityFacts(ids:referenceIDs.union([photoID])) == facts else { throw AIPhotoError.staleInput }
        let scope = PhotoSimilarityScope(configuration:configuration,target:target,references:references,unavailablePhotoIDs:unavailable,uninformativePhotoIDs:uninformative,timeZoneID:timeZoneID)
        let bytes = try scope.canonicalData()
        return PhotoSimilarityInput(scope:scope,request:try configuration.request(contextSHA256:AIContentDigest.sha256(bytes)))
    }
    func checkedPhotoSimilarityPolicy() throws -> AIFeaturePolicyRevision {
        guard let policy = try database.entities("aiPolicy",as:AIFeaturePolicyRevision.self).last(where:{ $0.feature == .photoSimilarity }) else { throw AILedgerError.unconfigured }
        guard policy.policy != .off else { throw AIPrivacyError.disabled }
        guard [.local,.ask].contains(policy.policy), policy.providerID == "apple-vision",policy.model == "VNGenerateImageFeaturePrintRequest" else { throw AILedgerError.requestMismatch }
        return policy
    }
    struct PhotoSimilarityFacts: Equatable {
        let photoID: UUID, recordSHA256: String
        let clockRevisionID: UUID?, locationRevisionID: UUID?
        let time: Date?, timeBasis: PhotoSimilarityReference.TimeBasis
        let coordinate: GeoCoordinate?, locationBasis: PhotoSimilarityReference.LocationBasis
        let placeName: String?
        let catalogSourceID: UUID, catalogFolder: String
        let camera: String?
        let metadata: PhotoMetadata
        func reference(previewSHA256: String) -> PhotoSimilarityReference {
            .init(photoID:photoID,photoRecordSHA256:recordSHA256,previewSHA256:previewSHA256,clockRevisionID:clockRevisionID,locationRevisionID:locationRevisionID,
                correctedTime:time,timeBasis:timeBasis,coordinate:coordinate,locationBasis:locationBasis,placeName:placeName)
        }
    }
    func photoSimilarityFacts(ids: Set<UUID>) throws -> [UUID:PhotoSimilarityFacts] {
        try database.execute("BEGIN DEFERRED")
        do {
            let result = try readPhotoSimilarityFacts(ids: ids)
            try database.execute("COMMIT"); return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
    func readPhotoSimilarityFacts(ids: Set<UUID>) throws -> [UUID:PhotoSimilarityFacts] {
            let photos = try database.photos().filter { ids.contains($0.id) }
            guard photos.count == ids.count else { throw AIPhotoError.staleInput }
            let clocks = try database.entities("clockRevision",as:ClockRevision.self).reduce(into:[UUID:ClockRevision]()) { $0[$1.photoID] = $1 }
            var locations: [UUID: PhotoLocationRevision] = [:], positions: [UUID: PhotoLocationRevision] = [:]
            for revision in try database.entities("locationRevision", as: PhotoLocationRevision.self) where ids.contains(revision.photoID) {
                locations[revision.photoID] = revision
                if revision.placeAssociationOnly != true { positions[revision.photoID] = revision }
            }
            // Each photo's facts stand alone: the photos are worked through in runs, all runs at once.
            let run = max(1, photos.count / (RoutingTuning.workers * 4) + 1)
            let found = try ParallelWork.orderedMap(Array(stride(from: 0, to: photos.count, by: run))) { first -> [PhotoSimilarityFacts] in
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                return try photos[first..<min(first + run, photos.count)].map { photo -> PhotoSimilarityFacts in
                        let latest = locations[photo.id]
                        let underlying = latest?.placeAssociationOnly == true ? positions[photo.id] : nil
                        let temporal = TemporalSnapshot(sources:[],points:[],clockRevisions:clocks[photo.id].map { [$0] } ?? [],
                            locationRevisions:[underlying, latest].compactMap { $0 },intervals:[])
                        let parameters = temporal.clockParameters(for:photo.id), position = temporal.mapPosition(for:photo)
                        let time = try? CameraClock.resolve(photo.metadata,parameters:parameters).corrected
                        let timeBasis: PhotoSimilarityReference.TimeBasis = time == nil ? .unknown
                            : parameters?.isEstimate == true ? .inferred
                            : (parameters?.reportedCaptureTime != nil ? .humanReported : (parameters == nil ? .embedded : .corrected))
                        let locationBasis: PhotoSimilarityReference.LocationBasis
                        switch position.basis {
                        case .embedded: locationBasis = .embedded
                        case .reviewedEstimate: locationBasis = .reviewedEstimate
                        case .humanAnchor: locationBasis = .humanAnchor
                        case .unknown, .proposal: locationBasis = .unknown
                        }
                        if let coordinate = position.coordinate { _ = try GeoCoordinate(latitude:coordinate.latitude,longitude:coordinate.longitude) }
                        return PhotoSimilarityFacts(photoID:photo.id,recordSHA256:AIContentDigest.sha256(try encoder.encode(photo)),clockRevisionID:temporal.clockRevision(for:photo.id)?.id,
                            locationRevisionID:temporal.locationRevision(for:photo.id)?.id,time:time,timeBasis:timeBasis,coordinate:position.coordinate,locationBasis:locationBasis,
                            placeName:temporal.locationRevision(for:photo.id)?.manualAnchor?.placeName.nonEmptyName,
                            catalogSourceID:photo.sourceID,catalogFolder:(photo.relativePath as NSString).deletingLastPathComponent,camera: photo.metadata.camera, metadata: photo.metadata)
                }
            }
            var result: [UUID:PhotoSimilarityFacts] = [:]
            for facts in found.joined() { result[facts.photoID] = facts }
            return result
    }
}
