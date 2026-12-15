import Foundation

extension LibrarySession {
    public func photoSimilaritySnapshot() throws -> PhotoSimilaritySnapshot {
        .init(jobs: try database.entities("photoSimilarityJob", as: PhotoSimilarityJob.self),
            results: try database.entities("photoSimilarityResult", as: PhotoSimilarityResult.self), ledger: try readAILedgerSnapshot())
    }

    @discardableResult public func enqueuePhotoSimilarity(_ input: PhotoSimilarityInput, consentID: UUID? = nil,
        forceNew: Bool = false) throws -> PhotoSimilarityJob {
        try aiTransaction {
            let policy = try checkedPhotoSimilarityPolicy()
            try assertCurrentPhotoSimilarity(input.scope)
            let bytes = try input.scope.canonicalData()
            let expected = try input.scope.configuration.request(contextSHA256: AIContentDigest.sha256(bytes))
            guard expected.fingerprint == input.request.fingerprint else { throw AILedgerError.requestMismatch }
            let state = try photoSimilaritySnapshot()
            if !forceNew, let existing = state.jobs.last(where: {
                $0.request.fingerprint == expected.fingerprint && $0.policyRevisionID == policy.id && state.state(for: $0.id) == .completed
            }) { return existing }
            let reservationID = UUID()
            _ = try reserveAIRequestRecord(expected, consentID: consentID, idempotencyKey: reservationID, now: Date())
            let rawID = try retainAIBytes(bytes, limit: PhotoSimilarityScope.maximumBytes, kind: "photoSimilarityScope")
            let value = PhotoSimilarityJob(id: UUID(), reservationID: reservationID, policyRevisionID: policy.id,
                request: expected, scopeRawID: rawID, createdAt: Date())
            try database.insert(value, id: value.id, kind: "photoSimilarityJob"); return value
        }
    }

    public func photoSimilarityScope(jobID: UUID) throws -> PhotoSimilarityScope {
        guard let job = try database.entities("photoSimilarityJob", as: PhotoSimilarityJob.self).first(where: { $0.id == jobID }) else {
            throw AIPhotoError.invalidContext
        }
        let bytes = try readAIBytes(id: job.scopeRawID, digest: job.request.contextSHA256, limit: PhotoSimilarityScope.maximumBytes)
        let scope = try JSONDecoder().decode(PhotoSimilarityScope.self, from: bytes)
        guard try scope.canonicalData() == bytes,
              try scope.configuration.request(contextSHA256: AIContentDigest.sha256(bytes)).fingerprint == job.request.fingerprint else {
            throw AILedgerError.requestMismatch
        }
        return scope
    }

    /// Only cached previews enter Vision. No original folder resolution or cloud
    /// inference occurs. Scores order candidates; they are never GPS confidence.
    public func executePhotoSimilarity(jobID: UUID,
        progress: (@Sendable (PhotoSimilarityProgress) async -> Void)? = nil) async throws -> PhotoSimilarityResult {
        let state = try photoSimilaritySnapshot()
        guard let job = state.jobs.first(where: { $0.id == jobID }), state.state(for: jobID) == .queued else {
            throw AIPhotoError.invalidContext
        }
        let scope = try photoSimilarityScope(jobID: jobID)
        try assertCurrentPhotoSimilarity(scope)
        _ = try claimAIRequest(reservationID: job.reservationID, request: job.request)
        var matches: [PhotoSimilarityMatch] = [], failed: [UUID] = [], compared = 0, cached = 0
        do {
            let cache = NativePhotoFeatureCache(configuration: scope.configuration, libraryURL: url)
            let target = try cache.feature(jpeg: photoSimilarityPreview(scope.target))
            if target.cached { cached += 1 }
            for (index, reference) in scope.references.enumerated() {
                try Task.checkCancellation()
                guard try checkedPhotoSimilarityPolicy().id == job.policyRevisionID else { throw AIPrivacyError.disabled }
                do {
                    let feature = try cache.feature(jpeg: photoSimilarityPreview(reference))
                    if feature.cached { cached += 1 }
                    let distance = try target.value.distance(to: feature.value)
                    compared += 1; matches.append(.init(reference: reference, distance: distance))
                    matches.sort { $0.distance == $1.distance ? $0.id.uuidString < $1.id.uuidString : $0.distance < $1.distance }
                    if matches.count > PhotoSimilarityResult.maximumMatches { matches.removeLast() }
                } catch is CancellationError { throw CancellationError() }
                catch { failed.append(reference.id) }
                if let progress { await progress(.init(processedCount: index + 1, totalCount: scope.references.count,
                    comparedCount: compared, cachedFeatureCount: cached)) }
                await Task.yield()
            }
            try Task.checkCancellation()
            guard try checkedPhotoSimilarityPolicy().id == job.policyRevisionID else { throw AIPrivacyError.disabled }
            try assertCurrentPhotoSimilarity(scope)
            return try savePhotoSimilarityResult(job: job, outcome: .completed, matches: matches, compared: compared,
                cached: cached, failed: failed, omitted: scope.unavailablePhotoIDs.count + scope.uninformativePhotoIDs.count + max(0, compared - matches.count), failure: nil)
        } catch {
            let cancelled = error is CancellationError
            _ = try? savePhotoSimilarityResult(job: job, outcome: cancelled ? .cancelled : .failed, matches: [],
                compared: compared, cached: cached, failed: failed,
                omitted: scope.referenceCount, failure: cancelled ? "사용자가 비교를 중단했습니다." : error.localizedDescription)
            throw error
        }
    }

    public func validatePhotoSimilarityResult(resultID: UUID) throws -> PhotoSimilarityResult {
        let state = try photoSimilaritySnapshot()
        guard let result = state.results.first(where: { $0.id == resultID && $0.outcome == .completed }),
              let job = state.jobs.first(where: { $0.id == result.jobID }), result.matches.count <= PhotoSimilarityResult.maximumMatches,
              Set(result.matches.map(\.id)).count == result.matches.count else { throw AIPhotoError.invalidContext }
        let scope = try photoSimilarityScope(jobID: job.id)
        try assertCurrentPhotoSimilarity(scope)
        guard result.matches.allSatisfy({ $0.distance.isFinite && $0.distance >= 0 && scope.references.contains($0.reference) }) else {
            throw AIPhotoError.invalidContext
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard state.ledger.settlements.last(where: { $0.reservationID == job.reservationID })?.responseSHA256 == AIContentDigest.sha256(try encoder.encode(result)) else {
            throw AIPhotoError.invalidContext
        }
        return result
    }

    func assertCurrentPhotoSimilarity(_ scope: PhotoSimilarityScope) throws {
        guard try NativePhotoSimilarityConfiguration.current() == scope.configuration else { throw AIPhotoError.staleInput }
        _ = try scope.canonicalData()
        let references = [scope.target] + scope.references
        let ids = Set(references.map(\.id) + scope.unavailablePhotoIDs + scope.uninformativePhotoIDs)
        let facts = try readPhotoSimilarityFacts(ids: ids)
        for reference in references {
            try Task.checkCancellation()
            guard facts[reference.id]?.reference(previewSHA256: reference.previewSHA256) == reference else { throw AIPhotoError.staleInput }
            _ = try photoSimilarityPreview(reference)
        }
    }

    private func photoSimilarityPreview(_ reference: PhotoSimilarityReference) throws -> Data {
        guard let data = boundedRetainedPhotoPreview(reference.id), validRetainedPhotoPreview(data, decode: false),
              AIContentDigest.sha256(data) == reference.previewSHA256 else { throw AIPhotoError.staleInput }
        return data
    }
    private func savePhotoSimilarityResult(job: PhotoSimilarityJob, outcome: PhotoSimilarityResult.Outcome,
        matches: [PhotoSimilarityMatch], compared: Int, cached: Int, failed: [UUID], omitted: Int, failure: String?) throws -> PhotoSimilarityResult {
        try aiTransaction {
            guard try database.entities("photoSimilarityResult", as: PhotoSimilarityResult.self).allSatisfy({ $0.jobID != job.id }) else {
                throw AIPhotoError.invalidContext
            }
            let value = PhotoSimilarityResult(id: UUID(), jobID: job.id, outcome: outcome, matches: matches,
                comparedCount: compared, cachedFeatureCount: cached, failedPhotoIDs: failed, omittedCount: omitted,
                failure: failure, createdAt: Date())
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            _ = try settleAIRequestRecord(reservationID: job.reservationID,
                outcome: outcome == .completed ? .succeeded : outcome == .cancelled ? .cancelled : .failed,
                actualCostMicros: 0, responseSHA256: AIContentDigest.sha256(try encoder.encode(value)), now: Date())
            try database.insert(value, id: value.id, kind: "photoSimilarityResult"); return value
        }
    }
}
