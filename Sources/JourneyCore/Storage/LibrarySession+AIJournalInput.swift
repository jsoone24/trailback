import Foundation

extension LibrarySession {
    public func prepareAIJournalInput(journalID: UUID, question: String, photoIDs: [UUID]? = nil, knowledgeIDs: [UUID]? = nil,
                                      visitIDs: [UUID]? = nil, routeIDs: [UUID]? = nil, photoReviewIDs: [UUID] = [],
                                      includeNarrative: Bool = true, allowSavedSources: Bool = false,
                                      usePhotoAssociations: Bool = false) throws -> AIJournalInput {
        try database.execute("BEGIN DEFERRED")
        do {
            let input = try readAIJournalInput(journalID: journalID, question: question, photoIDs: photoIDs, knowledgeIDs: knowledgeIDs,
                visitIDs: visitIDs, routeIDs: routeIDs, photoReviewIDs: photoReviewIDs, includeNarrative: includeNarrative,
                allowSavedSources: allowSavedSources, usePhotoAssociations: usePhotoAssociations)
            try database.execute("COMMIT"); return input
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
    func readAIJournalInput(journalID: UUID, question: String, photoIDs: [UUID]?, knowledgeIDs: [UUID]?, visitIDs: [UUID]?, routeIDs: [UUID]?,
                            photoReviewIDs: [UUID], includeNarrative: Bool, allowSavedSources: Bool,
                            usePhotoAssociations: Bool = false) throws -> AIJournalInput {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.utf8.count <= 2000 else { throw AIJournalError.invalidScope(String(localized: "회상에 도움이 될 질문을 짧게 적어주세요.")) }
        let journals = try readJournals()
        guard let day = journals.days.first(where: { $0.id == journalID }), let revision = journals.revision(for: journalID) else { throw AIJournalError.invalidScope(String(localized: "저장된 하루 기록을 선택하세요.")) }
        let current = try? journalSources(tripID: day.tripID, day: day.day, zoneID: day.timeZoneID, travelScope: day.travelScope)
        let currentSignature = try current.map { try journalSourceSignature($0) }
        // Reflecting a fresh baseline deliberately keeps selected historical references.
        // Those references still need an explicit saved-snapshot choice for AI use.
        let baselineChanged = revision.sourceSignature.map { currentSignature != $0 } ?? (current != revision.sources)
        let stale = baselineChanged || JournalSourceMerge.retainedCount(revision, current: current) > 0
        guard !stale || allowSavedSources else { throw AIJournalError.invalidScope(String(localized: "현재 자료와 저장 당시 자료가 다릅니다. 새 자료를 반영하거나 저장 당시 자료로 제안받을지 직접 선택하세요.")) }
        let selectedPhotos = try journalAISelection(photoIDs, curated: revision.photoIDs, limit: 16)
        let selectedResearch = try journalAISelection(knowledgeIDs, curated: revision.knowledgeIDs, limit: 8)
        let selectedVisits = try journalAISelection(visitIDs, curated: revision.visitIDs, limit: 8)
        let selectedRoutes = try journalAISelection(routeIDs, curated: revision.routeIDs ?? [], limit: 8)
        let photos = try selectedPhotos.map { id -> AIJournalContext.Photo in
            guard let value = revision.sources.photos.first(where: { $0.photoID == id }) else { throw AIJournalError.staleInput }
            return .init(id: id, time: value.time, locationBasis: value.locationBasis, humanPlaceName: value.manualAnchor?.placeName.nonEmptyName)
        }
        let knowledge = try readKnowledge()
        let photoLinks = usePhotoAssociations ? try latestKnowledgeEvidenceLinks(for: Set(selectedResearch)) : [:]
        let research = try selectedResearch.map { id -> AIJournalContext.Research in
            guard let saved = revision.sources.knowledge.first(where: { $0.id == id }),
                  let capture = knowledge.captures.first(where: { $0.id == id }),
                  let source = knowledge.revisions.first(where: { $0.id == saved.revisionID && $0.itemID == id }) else { throw AIJournalError.staleInput }
            let text = [capture.originalText, source.notes].filter { !$0.isEmpty }.joined(separator: "\n"), excerpt = String(text.prefix(512))
            let association: AIJournalContext.Research.PhotoAssociation?
            if let link = photoLinks[id], !link.photoIDs.isEmpty {
                let matchesTrip = Self.matchesChapterTrip(link, current: current?.tripRevisionID, saved: revision.sources.tripRevisionID)
                let linked = Set(link.photoIDs)
                association = .init(linkRevisionID: link.id, photoIDs: matchesTrip ? selectedPhotos.filter(linked.contains) : [])
            } else { association = nil }
            return .init(id: id, revisionID: saved.revisionID, title: saved.title, classification: saved.classification, place: saved.place,
                excerpt: excerpt, excerptTruncated: excerpt != text, sourceHost: saved.sourceURL.flatMap { URLComponents(string: $0)?.host },
                photoAssociation: association)
        }
        let visits = try selectedVisits.map { id -> AIJournalContext.Visit in
            guard let value = revision.sources.visits.first(where: { $0.id == id }) else { throw AIJournalError.staleInput }
            return .init(id: id, title: value.title, start: value.start, end: value.end, method: value.method, associationState: .inferred)
        }
        let routes = try selectedRoutes.map { id -> AIJournalContext.Route in
            guard let value = revision.sources.routes?.first(where: { $0.id == id }) else { throw AIJournalError.staleInput }
            return .init(id: id, title: value.title, kind: value.kind, start: value.start, end: value.end,
                modes: Array(Set(value.parts.map(\.mode))).sorted(), hasUnknownParts: value.parts.contains { $0.state == .unknown || $0.geometry == nil }, associationState: .inferred)
        }
        let sceneNotes = try journalAISceneNotes(photoReviewIDs, photoIDs: Set(selectedPhotos))
        let story=revision.storyText,excerpt = String(story.prefix(512))
        let memory: AIJournalContext.Memory? = includeNarrative && !excerpt.isEmpty ? .init(excerpt: excerpt, excerptTruncated: excerpt != story) : nil
        let version = usePhotoAssociations ? AIJournalContext.photoAssociationVersion : "journal-assistance-v1"
        return try AIJournalInput(context: AIJournalContext(version: version, journalID: journalID, journalRevisionID: revision.id,
            tripID: day.tripID, savedTripRevisionID: revision.sources.tripRevisionID, tripTitle: revision.sources.tripTitle, journalTitle: revision.title,
            day: day.displayDate, timeZoneID: day.timeZoneID, question: question, allowSavedSources: allowSavedSources, sourceWasStale: stale,
            savedSourceSignature: journalSourceSignature(revision.sources), currentSourceSignature: currentSignature, includesNarrative: includeNarrative, memory: memory,
            availableCounts: .init(photos: revision.photoIDs.count, research: revision.knowledgeIDs.count, visits: revision.visitIDs.count, routes: revision.routeIDs?.count ?? 0),
            photos: photos, research: research, visits: visits, routes: routes, sceneNotes: sceneNotes))
    }
    private func journalAISelection(_ requested: [UUID]?, curated: [UUID], limit: Int) throws -> [UUID] {
        let ids = requested ?? curated, selected = Set(ids)
        guard ids.count <= limit, selected.count == ids.count, selected.isSubset(of: Set(curated)) else {
            throw AIJournalError.invalidScope(String(localized: "이 하루 기록에서 고른 근거만 중복 없이 선택하세요. 종류별 선택 수를 줄여 다시 준비할 수 있습니다."))
        }
        return curated.filter { selected.contains($0) }
    }
    private func journalAISceneNotes(_ ids: [UUID], photoIDs: Set<UUID>) throws -> [AIJournalContext.SceneNote] {
        guard ids.count <= 8, Set(ids).count == ids.count else { throw AIJournalError.invalidScope(String(localized: "검토한 사진 설명을 중복 없이 8개 이하로 선택하세요.")) }
        guard !ids.isEmpty else { return [] }
        let state = try readAIPhotoSnapshot()
        return try ids.sorted { $0.uuidString < $1.uuidString }.map { id in
            guard let human = state.reviews.first(where: { $0.id == id }), human.decision != .dismiss,
                  state.reviews.last(where: { $0.resultID == human.resultID })?.id == id,
                  let result = state.results.first(where: { $0.id == human.resultID }), result.validationIssue == nil,
                  let job = state.jobs.first(where: { $0.id == result.jobID }), job.stage == .scene, photoIDs.contains(job.context.photoID),
                  try OllamaPhotoAnalysis.decodeScene(aiPhotoRawResponse(resultID: result.id), expectedModel: job.request.model, templateVersion: job.request.templateVersion) == result.scene else {
                throw AIJournalError.invalidScope(String(localized: "선택한 사진의 최신 검토 설명만 포함할 수 있습니다. 제외되거나 바뀐 설명을 다시 확인하세요."))
            }
            let excerpt = String(human.text.prefix(512))
            return AIJournalContext.SceneNote(photoID: job.context.photoID, resultID: result.id, reviewID: id, model: job.request.model,
                originalSHA256: job.context.originalSHA256, excerpt: excerpt, excerptTruncated: excerpt != human.text)
        }
    }
}
