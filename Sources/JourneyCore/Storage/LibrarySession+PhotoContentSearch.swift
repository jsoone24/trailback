import Foundation

extension LibrarySession {
    func readPhotoContentIndex(photos: [PhotoRecord], changedPhotoIDs: Set<UUID>, width: Int = RoutingTuning.workers) throws -> PhotoContentIndex {
        let reviewRows = try database.rows("SELECT payload FROM entities WHERE kind=? ORDER BY rowid", [.text("aiPhotoReview")])
        guard !reviewRows.isEmpty else { return .empty }
        let jobRows = try database.rows("SELECT payload FROM entities WHERE kind=? ORDER BY rowid", [.text("aiPhotoJob")])
        let resultRows = try database.rows("SELECT payload FROM entities WHERE kind=? ORDER BY rowid", [.text("aiPhotoResult")])
        guard let (reviews, jobRecords, resultRecords) = Self.decodePhotoContentRecords(reviewRows, jobRows, resultRows, width: width) else {
            // An unreadable latest revision must not expose earlier, possibly withdrawn words.
            return PhotoContentIndex(documents: [], excludedDescriptionCount: 0, historyUnavailable: true)
        }
        let jobs = jobRecords.reduce(into: [UUID: AIPhotoJob]()) { $0[$1.id] = $1 }
        let results = resultRecords.reduce(into: [UUID: AIPhotoResult]()) { $0[$1.id] = $1 }
        let currentPhotos = photos.reduce(into: [UUID: PhotoRecord]()) { $0[$1.id] = $1 }
        guard jobs.count == jobRecords.count, results.count == resultRecords.count,
              Set(reviews.map(\.id)).count == reviews.count, currentPhotos.count == photos.count else {
            return PhotoContentIndex(documents: [], excludedDescriptionCount: 0, historyUnavailable: true)
        }
        var latest: [UUID: (AIPhotoReviewRevision, AIPhotoResult, AIPhotoJob)] = [:]
        // entities() preserves append order. A dismissal must not resurrect an older result.
        for human in reviews {
            guard let result = results[human.resultID], let job = jobs[result.jobID] else {
                return PhotoContentIndex(documents: [], excludedDescriptionCount: 0, historyUnavailable: true)
            }
            guard job.stage == .scene else { continue }
            latest[job.context.photoID] = (human, result, job)
        }
        // One order for every pass below: the dictionary's own.
        let entries = latest.map { PhotoContentEntry(photoID: $0.key, human: $0.value.0, result: $0.value.1, job: $0.value.2) }
        let width = entries.count < 8 ? 1 : width
        guard width > 1 else { return try photoContentIndexInTurn(entries, photos: currentPhotos, changedPhotoIDs: changedPhotoIDs) }
        func inParts() throws -> PhotoContentIndex {
            // Each description's own checks on all cores; its stored model answer read here, in order, on
            // the library's connection; the answer's digest and scene checked on all cores again.
            let checked = try ParallelWork.orderedMap(entries, width: width, observesTask: false) {
                Self.photoContentCheck($0, photos: currentPhotos, changedPhotoIDs: changedPhotoIDs)
            }
            let raws: [Swift.Result<Data?, Error>?] = checked.indices.map { index in
                guard case .read = checked[index] else { return nil }
                let entry = entries[index]
                return Swift.Result { try aiBytesRow(id: entry.result.rawID, digest: entry.result.responseSHA256, limit: OllamaPhotoAnalysis.maximumResponseBytes) }
            }
            let verdicts = try ParallelWork.orderedMap(Array(entries.indices), width: width, observesTask: false) { index -> PhotoContentCheck in
                guard let raw = raws[index] else { return checked[index] }
                return Self.photoContentDocument(entries[index], raw: raw).map(PhotoContentCheck.document) ?? .excluded
            }
            var found: [PhotoContentDocument] = []
            var excluded = 0
            for verdict in verdicts {
                switch verdict {
                case .skip, .read: continue
                case .excluded: excluded += 1
                case .document(let document): found.append(document)
                }
            }
            return PhotoContentIndex(documents: found, excludedDescriptionCount: excluded)
        }
        let index = try inParts()
        if RoutingTuning.verifies {
            // The stored answers are read afresh by each run: another process may commit in between.
            RoutingTuning.expectAgreement(index, parallel: inParts, plain: {
                try photoContentIndexInTurn(entries, photos: currentPhotos, changedPhotoIDs: changedPhotoIDs)
            }, "photo descriptions checked in parallel differ")
        }
        return index
    }

    /// The three record kinds decoded side by side (each in parts when long); nil when any row cannot
    /// be read, as decoding them one after another gave.
    static func decodePhotoContentRecords(_ reviewRows: [Data], _ jobRows: [Data], _ resultRows: [Data], width: Int)
        -> ([AIPhotoReviewRevision], [AIPhotoJob], [AIPhotoResult])? {
        enum Decoded { case reviews([AIPhotoReviewRevision]), jobs([AIPhotoJob]), results([AIPhotoResult]) }
        let width = reviewRows.count + jobRows.count + resultRows.count < 24 ? 1 : width
        guard let decoded = try? ParallelWork.orderedMap([0, 1, 2], width: width, observesTask: false, { kind -> Decoded in
            switch kind {
            case 0: .reviews(try Database.decodeRows(reviewRows, as: AIPhotoReviewRevision.self, width: width))
            case 1: .jobs(try Database.decodeRows(jobRows, as: AIPhotoJob.self, width: width))
            default: .results(try Database.decodeRows(resultRows, as: AIPhotoResult.self, width: width))
            }
        }), case .reviews(let reviews) = decoded[0], case .jobs(let jobs) = decoded[1], case .results(let results) = decoded[2] else { return nil }
        return (reviews, jobs, results)
    }

    /// One photo's latest reviewed description with the model answer and job it reviews.
    struct PhotoContentEntry {
        let photoID: UUID
        let human: AIPhotoReviewRevision
        let result: AIPhotoResult
        let job: AIPhotoJob
    }

    /// What a description's own records say before its stored model answer is read (`read`), and
    /// what it comes to once read.
    enum PhotoContentCheck: Equatable { case skip, excluded, read, document(PhotoContentDocument) }

    static func photoContentCheck(_ entry: PhotoContentEntry, photos: [UUID: PhotoRecord], changedPhotoIDs: Set<UUID>) -> PhotoContentCheck {
        let (human, result, job) = (entry.human, entry.result, entry.job)
        guard human.decision != .dismiss else { return .skip }
        guard let photo = photos[entry.photoID], !changedPhotoIDs.contains(entry.photoID),
              photo.contentDigest == job.context.originalSHA256, result.validationIssue == nil,
              !human.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, human.text.count <= 8000 else { return .excluded }
        guard job.request.feature == .vision, let canonical = try? job.context.canonicalData(),
              job.inputFingerprint == AIContentDigest.sha256(canonical) else { return .excluded }
        return .read
    }

    /// The searchable document of a description whose stored model answer `raw` was read for it; nil
    /// when the answer is missing, altered, or no longer the scene that was reviewed.
    static func photoContentDocument(_ entry: PhotoContentEntry, raw: Swift.Result<Data?, Error>) -> PhotoContentDocument? {
        let (human, result, job) = (entry.human, entry.result, entry.job)
        guard let raw = try? verifiedAIBytes(raw.get(), digest: result.responseSHA256),
              let scene = try? OllamaPhotoAnalysis.decodeScene(raw, expectedModel: job.request.model, templateVersion: job.request.templateVersion),
              scene == result.scene else { return nil }
        return PhotoContentDocument(photoID: entry.photoID, jobID: job.id, resultID: result.id, reviewID: human.id,
            originalSHA256: job.context.originalSHA256, text: human.text, model: job.request.model, reviewedAt: human.createdAt)
    }

    /// The one-at-a-time loop: each description checked, its answer read and checked, in turn.
    func photoContentIndexInTurn(_ entries: [PhotoContentEntry], photos currentPhotos: [UUID: PhotoRecord], changedPhotoIDs: Set<UUID>) throws -> PhotoContentIndex {
        var documents: [PhotoContentDocument] = []
        var excluded = 0
        for entry in entries {
            let (photoID, human, result, job) = (entry.photoID, entry.human, entry.result, entry.job)
            guard human.decision != .dismiss else { continue }
            guard let photo = currentPhotos[photoID], !changedPhotoIDs.contains(photoID),
                  photo.contentDigest == job.context.originalSHA256, result.validationIssue == nil,
                  !human.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, human.text.count <= 8000 else {
                excluded += 1; continue
            }
            do {
                guard job.request.feature == .vision,
                      job.inputFingerprint == AIContentDigest.sha256(try job.context.canonicalData()) else {
                    excluded += 1; continue
                }
                let raw = try readAIBytes(id: result.rawID, digest: result.responseSHA256, limit: OllamaPhotoAnalysis.maximumResponseBytes)
                guard try OllamaPhotoAnalysis.decodeScene(raw, expectedModel: job.request.model, templateVersion: job.request.templateVersion) == result.scene else {
                    excluded += 1; continue
                }
                documents.append(PhotoContentDocument(photoID: photoID, jobID: job.id, resultID: result.id, reviewID: human.id,
                    originalSHA256: job.context.originalSHA256, text: human.text, model: job.request.model, reviewedAt: human.createdAt))
            } catch {
                // A broken interpretation must not make the photo library itself unreadable.
                excluded += 1
            }
        }
        return PhotoContentIndex(documents: documents, excludedDescriptionCount: excluded)
    }
}
