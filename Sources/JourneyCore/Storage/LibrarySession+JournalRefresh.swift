import Foundation

extension LibrarySession {
    func journalSourceSignature(_ sources: JournalSources) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return FileDigest.sha256(try encoder.encode(sources))
    }
    public func previewJournalSourceRefresh(journalID: UUID) throws -> JournalSourceRefresh {
        try database.execute("BEGIN DEFERRED")
        do { let result = try readJournalSourceRefresh(journalID); try database.execute("COMMIT"); return result }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    private func readJournalSourceRefresh(_ id: UUID) throws -> JournalSourceRefresh {
        let state = try readJournals()
        guard let day = state.days.first(where: { $0.id == id }), let previous = state.revision(for: id) else { throw JournalError.invalid(String(localized: "하루 기록을 찾을 수 없습니다.")) }
        let workspace = try tripWorkspace(tripID: day.tripID)
        let current = try journalSources(workspace: workspace, day: day.day, zoneID: day.timeZoneID, travelScope: day.travelScope)
        var preview = JournalSourceRefresh(journalID: id, expectedRevisionID: previous.id, sourceSignature: try journalSourceSignature(current),
            currentSources: current, day: day, routeAttachments: try JournalRouteAttachmentGroup.candidates(revision: previous, fresh: current, observations: workspace.observations),
            retainedReferenceCount: JournalSourceMerge.retainedCount(previous, current: current))
        let oldPhotoIDs = Set(previous.sources.photos.map(\.id))
        if current.photos.contains(where: { !oldPhotoIDs.contains($0.id) }) {
            let landmarks = try recallLandmarkVisits(tripID: day.tripID)
            let contexts = try RecallPhotoEpisodeContext.sources(in: workspace, reviews: tripReviews(), landmarks: landmarks)
            let areaNames = (try? offlinePlaceNames()) ?? [:]
            preview.arrivalGroups = try JournalArrivalGroup.proposals(previous: previous, fresh: current, day: day, contexts: contexts,
                areaName: { areaNames[OfflinePlaceNameSet.key($0)]?.name }, landmarks: landmarks)
        }
        return preview
    }
    @discardableResult public func refreshJournalSources(journalID: UUID, expectedRevisionID: UUID, expectedSourceSignature: String,
        linking selection: Set<JournalRouteAttachment> = [], adding groups: Set<JournalArrivalGroup> = []) throws -> JournalRevision {
        try journalTransaction {
            let preview = try readJournalSourceRefresh(journalID)
            guard preview.expectedRevisionID == expectedRevisionID else { throw JournalError.changed }
            guard preview.sourceSignature == expectedSourceSignature else { throw JournalError.invalid(String(localized: "검토하는 동안 여행 자료가 바뀌었습니다. 최신 자료를 다시 검토하세요.")) }
            guard let previous = try readJournals().revision(for: journalID) else { throw JournalError.invalid(String(localized: "하루 기록을 찾을 수 없습니다.")) }
            let old = previous.sources, fresh = preview.currentSources
            let merged = JournalSources(version: fresh.version, tripRevisionID: fresh.tripRevisionID, tripTitle: fresh.tripTitle,
                photos: JournalSourceMerge.preservingSelected(old.photos, fresh: fresh.photos, selected: previous.photoIDs),
                knowledge: JournalSourceMerge.preservingSelected(old.knowledge, fresh: fresh.knowledge, selected: previous.knowledgeIDs),
                visits: JournalSourceMerge.preservingSelected(old.visits, fresh: fresh.visits, selected: previous.visitIDs),
                routes: JournalSourceMerge.preservingSelected(old.routes ?? [], fresh: fresh.routes ?? [], selected: previous.routeIDs ?? []), travelScope: fresh.travelScope)
            var cells = previous.cells
            var routeIDs = previous.routeIDs ?? []
            var photoIDs = previous.photoIDs
            if !selection.isEmpty || !groups.isEmpty {
                let allowed = Set(preview.routeAttachments.flatMap { $0.targets.map(\.id) })
                guard selection.isSubset(of: allowed) else { throw JournalError.invalid(String(localized: "경로와 사진 묶음이 달라졌습니다. 새 자료를 다시 검토하세요.")) }
                let chosen = Dictionary(grouping: preview.routeAttachments.flatMap { $0.targets.map(\.id) }.filter(selection.contains), by: \.cellID)
                var updated = try JournalNotebook(revision: previous).cells
                for index in updated.indices {
                    guard let links = chosen[updated[index].id] else { continue }
                    updated[index].routeIDs.append(contentsOf: links.map(\.routeID))
                }
                guard groups.isSubset(of: Set(preview.arrivalGroups)) else { throw JournalError.changed }
                for group in preview.arrivalGroups where groups.contains(group) {
                    updated.append(.init(kind: .photoGroup, title: group.title, photoIDs: group.photoIDs,
                                         coverPhotoID: group.photoIDs.first, origin: .sourceDraft))
                }
                let notebook = try JournalNotebook(cells: updated)
                photoIDs = notebook.photoIDs
                cells = notebook.cells
                routeIDs = notebook.routeIDs
            }
            return try persistJournal(journalID: journalID, previous: previous.id, title: previous.title, narrative: previous.narrative,
                photoIDs: photoIDs, knowledgeIDs: previous.knowledgeIDs, visitIDs: previous.visitIDs, routeIDs: routeIDs,
                sources: merged, sourceSignature: preview.sourceSignature, aiReferences: previous.aiReferences, cells:cells, origin: .sourceRefresh, restoredFrom: nil,
                chapterReferences: previous.chapterReferences)
        }
    }
}
