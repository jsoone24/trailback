import Foundation

extension LibrarySession {
    /// Validates an existing human review. No inference or external lookup is performed.
    public func prepareAIPhotoPlaceReference(photoID: UUID, reviewID: UUID) throws -> AIPhotoPlaceReference {
        try aiPhotoPlaceReference(photoID:photoID,reviewID:reviewID,requireCurrent:true)
    }
    /// Read an immutable prior human review after reopen, independently of the current AI input.
    public func retainedAIPhotoPlaceReview(_ reference:AIPhotoPlaceReference) throws -> AIPhotoReviewRevision {
        let state = try readAIPhotoSnapshot()
        guard let photo = try database.photo(id: reference.photoID),
              let review = state.reviews.first(where:{ $0.id == reference.reviewID }),
              try aiPhotoPlaceReference(photo:photo,reviewID:reference.reviewID,requireCurrent:false,state:state) == reference else {
            throw AIPhotoError.invalidContext
        }
        return review
    }

    func aiPhotoPlaceReference(photoID:UUID,reviewID:UUID,requireCurrent:Bool) throws -> AIPhotoPlaceReference {
        let state = try readAIPhotoSnapshot()
        guard let photo = try database.photo(id: photoID) else { throw AIPhotoError.invalidContext }
        return try aiPhotoPlaceReference(photo:photo,reviewID:reviewID,requireCurrent:requireCurrent,state:state)
    }

    func verifyAIPhotoPlaceReferences(_ references:[AIPhotoPlaceReference]) throws {
        guard !references.isEmpty else { return }
        let state = try readAIPhotoSnapshot()
        let photos = Dictionary(uniqueKeysWithValues:try database.photos().map { ($0.id,$0) })
        var verified:[UUID:AIPhotoPlaceReference] = [:]
        for reference in references {
            try Task.checkCancellation()
            if verified[reference.reviewID] == nil {
                guard let photo = photos[reference.photoID] else { throw AIPhotoError.invalidContext }
                verified[reference.reviewID] = try aiPhotoPlaceReference(photo:photo,reviewID:reference.reviewID,requireCurrent:false,state:state)
            }
            guard verified[reference.reviewID] == reference else { throw AIPhotoError.invalidContext }
        }
    }

    private func aiPhotoPlaceReference(photo:PhotoRecord,reviewID:UUID,requireCurrent:Bool,state:AIPhotoSnapshot) throws -> AIPhotoPlaceReference {
        let photoID = photo.id
        guard let review = state.reviews.first(where:{ $0.id == reviewID }), review.decision != .dismiss,
              !review.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              let result = state.results.first(where:{ $0.id == review.resultID }), result.validationIssue == nil,
              let job = state.jobs.first(where:{ $0.id == result.jobID }), job.context.photoID == photoID,
              photo.contentDigest == nil || photo.contentDigest == job.context.originalSHA256 else { throw AIPhotoError.invalidContext }
        let input = try aiPhotoInput(jobID:job.id,state:state)
        if requireCurrent {
            guard state.reviews.last(where:{ $0.resultID == result.id })?.id == reviewID else { throw AIPhotoError.staleInput }
            try assertCurrentAIPhotoInput(input)
        }
        let raw = try aiPhotoRawResponse(result:result)
        if job.stage == .scene {
            guard try OllamaPhotoAnalysis.decodeScene(raw,expectedModel: job.request.model, templateVersion: job.request.templateVersion) == result.scene else { throw AIPhotoError.invalidResponse }
        } else {
            guard try OllamaPhotoAnalysis.decodeCorrelation(raw,expectedModel:job.request.model,context:job.context,templateVersion:job.request.templateVersion) == result.correlation else { throw AIPhotoError.invalidResponse }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return AIPhotoPlaceReference(photoID:photoID,originalSHA256:job.context.originalSHA256,jobID:job.id,resultID:result.id,
            responseSHA256:result.responseSHA256,reviewID:review.id,reviewSHA256:AIContentDigest.sha256(try encoder.encode(review)),
            model:job.request.model,templateVersion:job.request.templateVersion)
    }
}
