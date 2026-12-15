import Foundation

extension LibrarySession {
    /// Restore the derived state that preceded one applied review. Both changed
    /// fields must still be current; later human edits cannot be overwritten.
    @discardableResult public func restorePhotoMetadataReview(reviewID: UUID, reason: String) throws -> PhotoMetadataReviewRevision {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty, reason.count <= 4000 else { throw AIPhotoError.invalidContext }
        try database.execute("BEGIN IMMEDIATE")
        do {
            guard let reviewed = try database.entities("photoMetadataReview", as: PhotoMetadataReviewRevision.self)
                .first(where: { $0.id == reviewID && $0.decision == .apply }),
                  let photo = try database.photo(id: reviewed.suggestion.target.photoID) else { throw AIPhotoError.invalidContext }
            let state = try temporalSnapshot()
            let photoID = photo.id
            guard reviewed.clockRevisionID == nil || state.clockRevision(for: photoID)?.id == reviewed.clockRevisionID,
                  reviewed.locationRevisionID == nil || state.locationRevision(for: photoID)?.id == reviewed.locationRevisionID else { throw AIPhotoError.staleInput }
            var clockID: UUID?, locationID: UUID?
            if let appliedID = reviewed.clockRevisionID {
                guard let applied = state.clockRevisions.first(where: { $0.id == appliedID && $0.photoID == photoID }) else { throw AIPhotoError.staleInput }
                let previous = state.clockRevisions.first { $0.id == applied.supersedesID && $0.photoID == photoID }
                guard applied.supersedesID == nil || previous != nil else { throw AIPhotoError.staleInput }
                _ = try CameraClock.resolve(photo.metadata, parameters: previous?.parameters)
                let restored = ClockRevision(id: UUID(), photoID: photoID, parameters: previous?.parameters, createdAt: Date(),
                    reason: reason + " · 사진 보정 검토 \(reviewID) 이전 시계 설정 복원", supersedesID: applied.id)
                try database.insert(restored, id: restored.id, kind: "clockRevision"); clockID = restored.id
            }
            if let appliedID = reviewed.locationRevisionID {
                guard let applied = state.locationRevisions.first(where: { $0.id == appliedID && $0.photoID == photoID }) else { throw AIPhotoError.staleInput }
                let previous = state.locationRevisions.first { $0.id == applied.supersedesID && $0.photoID == photoID }
                guard applied.supersedesID == nil || previous != nil else { throw AIPhotoError.staleInput }
                if let reference = previous?.manualAnchor?.aiExplanation { try verifyAIPhotoPlaceReferences([reference]) }
                try verifyPhotoMapPlaceReferences(previous?.manualAnchor?.mapPlace.map { [$0] } ?? [])
                let currentClockID = clockID ?? state.clockRevision(for: photoID)?.id
                if applied.placeAssociationOnly == true {
                    // Undoing a label never creates a new routing position.
                    let restored = PhotoLocationRevision(id: UUID(), photoID: photoID, estimate: previous?.estimate,
                        correctedTime: previous?.correctedTime, clockRevisionID: previous?.clockRevisionID, createdAt: Date(),
                        reason: reason, supersedesID: applied.id, manualAnchor: previous?.manualAnchor, placeAssociationOnly: true)
                    try database.insert(restored, id: restored.id, kind: "locationRevision"); locationID = restored.id
                } else {
                    let priorPosition: PhotoLocationRevision?
                    if previous?.placeAssociationOnly == true {
                        priorPosition = state.locationRevisions.prefix { $0.id != applied.id }.last {
                            $0.photoID == photoID && $0.placeAssociationOnly != true
                        }
                        if let reference = priorPosition?.manualAnchor?.aiExplanation { try verifyAIPhotoPlaceReferences([reference]) }
                        try verifyPhotoMapPlaceReferences(priorPosition?.manualAnchor?.mapPlace.map { [$0] } ?? [])
                    } else { priorPosition = previous }
                    // A prior estimated geotag must be recomputed against retained
                    // raw sources and the restored clock before it can reappear.
                    if let estimate = priorPosition?.estimate, let time = priorPosition?.correctedTime {
                        let validated = try prepareGeotagRevisions([.init(photoID: photoID, correctedTime: time,
                            clockRevisionID: currentClockID, estimate: estimate)])[0]
                        let restored = PhotoLocationRevision(id: UUID(), photoID: photoID, estimate: validated.estimate,
                            correctedTime: validated.correctedTime, clockRevisionID: currentClockID, createdAt: Date(), reason: reason,
                            supersedesID: applied.id)
                        try database.insert(restored, id: restored.id, kind: "locationRevision"); locationID = restored.id
                    } else {
                        let restored = PhotoLocationRevision(id: UUID(), photoID: photoID, estimate: nil, correctedTime: nil,
                            clockRevisionID: currentClockID, createdAt: Date(), reason: reason + " · 사진 보정 검토 \(reviewID) 이전 장소 연결 복원",
                            supersedesID: applied.id, manualAnchor: priorPosition?.manualAnchor)
                        try database.insert(restored, id: restored.id, kind: "locationRevision"); locationID = restored.id
                    }
                    if let previous, previous.isNameOnlyAssociation {
                        let label = PhotoLocationRevision(id: UUID(), photoID: photoID, estimate: nil, correctedTime: nil,
                            clockRevisionID: currentClockID, createdAt: Date(), reason: reason, supersedesID: locationID,
                            manualAnchor: previous.manualAnchor, placeAssociationOnly: true)
                        try database.insert(label, id: label.id, kind: "locationRevision"); locationID = label.id
                    }
                }
            }
            let value = PhotoMetadataReviewRevision(id: UUID(), suggestion: reviewed.suggestion, decision: .restore, reason: reason,
                locationRevisionID: locationID, clockRevisionID: clockID, createdAt: Date(), supersedesID: reviewed.id)
            try database.insert(value, id: value.id, kind: "photoMetadataReview")
            try Task.checkCancellation(); try database.execute("COMMIT"); return value
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
}
