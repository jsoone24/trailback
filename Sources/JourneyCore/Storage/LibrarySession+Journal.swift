import Foundation

extension LibrarySession {
    public func journalSnapshot() throws -> JournalSnapshot {
        try database.execute("BEGIN DEFERRED")
        do {
            // The stamp is read inside the read transaction, so it names the state the rows are read from.
            var trace = SnapshotStepTrace("journal")
            let stamp = try? database.readSnapshot()
            if let stamp, let cached = journalSnapshotCache, cached.stamp == stamp {
                try database.execute("COMMIT"); trace.step("kept"); return cached.snapshot
            }
            trace.step(stamp == nil ? "no stamp" : journalSnapshotCache == nil ? "first read" : "stamp changed")
            let result = try readJournals()
            trace.step("read \(result.days.count) days, \(result.revisions.count) revisions")
            journalSnapshotCache = stamp.map { ($0, result) }
            try database.execute("COMMIT")
            return result
        }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    /// The journals as `journalSnapshot` keeps them: for a read already inside a transaction (the stays, read with the trip), so the day's
    /// first itinerary does not decode the same rows again. The stamp names the state the rows are read from.
    func journalsSharingCache() throws -> JournalSnapshot {
        let stamp = try? database.readSnapshot()
        if let stamp, let cached = journalSnapshotCache, cached.stamp == stamp { return cached.snapshot }
        let result = try readJournals()
        if let stamp { journalSnapshotCache = (stamp, result) }
        return result
    }
    /// The trip's day records with their newest revision only (what the stays and the written days read): when the whole
    /// snapshot is already kept it is that, else the older revisions of every day of every trip are not decoded.
    func journalsOfTrip(_ tripID: UUID) throws -> JournalSnapshot {
        let stamp = try? database.readSnapshot()
        if let stamp, let cached = journalSnapshotCache, cached.stamp == stamp { return cached.snapshot }
        if let stamp, let cached = tripJournalCache, cached.stamp == stamp, cached.tripID == tripID { return cached.snapshot }
        let days = try database.entities("journalDay", as: JournalDay.self).filter { $0.tripID == tripID }
        let snapshot = JournalSnapshot(days: days, revisions: try database.latestJournalRevisions(journalIDs: Set(days.map(\.id))))
        if let stamp { tripJournalCache = (stamp, tripID, snapshot) }
        return snapshot
    }
    /// `journalSnapshot` for the one trip's days, each with its newest revision only (`journalsOfTrip`): for a read that asks for nothing else.
    public func journalSnapshot(ofTrip tripID: UUID) throws -> JournalSnapshot {
        try database.execute("BEGIN DEFERRED")
        do { let result = try journalsOfTrip(tripID); try database.execute("COMMIT"); return result }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    /// The days of the trip that hold the owner's own words (`JournalSnapshot.writtenDays`), from the trip's newest revisions alone.
    public func writtenJournalDays(tripID: UUID) throws -> Set<String> {
        try database.execute("BEGIN DEFERRED")
        do { let days = try journalsOfTrip(tripID).writtenDays(tripID: tripID); try database.execute("COMMIT"); return days }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    func readJournals() throws -> JournalSnapshot {
        try JournalSnapshot(days: database.entities("journalDay", as: JournalDay.self), revisions: database.entities("journalRevision", as: JournalRevision.self))
    }
    public func journalWorkspace(journalID: UUID) throws -> JournalWorkspace {
        try database.execute("BEGIN DEFERRED")
        do { let result = try readJournalWorkspace(journalID); try database.execute("COMMIT"); return result }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    func readJournalWorkspace(_ id: UUID) throws -> JournalWorkspace {
        let state = try readJournals()
        guard let day = state.days.first(where: { $0.id == id }), let revision = state.revision(for: id) else { throw JournalError.invalid(String(localized: "하루 기록을 찾을 수 없습니다.")) }
        let current = try? journalSources(tripID: day.tripID, day: day.day, zoneID: day.timeZoneID, travelScope: day.travelScope)
        let stale: Bool
        if let signature = revision.sourceSignature { stale = try current.map { try journalSourceSignature($0) } != signature }
        else { stale = current != revision.sources }
        return JournalWorkspace(day: day, revision: revision, history: state.revisions.filter { $0.journalID == id }, isSourceStale: stale,
            retainedReferenceCount: JournalSourceMerge.retainedCount(revision, current: current))
    }
    /// An explicit deterministic starter; narrative is empty, with no model call or invented memory.
    @discardableResult public func startJournalTravelDay(tripID: UUID, day: TripRecallDay) throws -> JournalWorkspace {
        try journalTransaction { try readOrStartTravelJournal(tripID: tripID, day: day) }
    }
    /// `startJournalTravelDay` and `journalSnapshot` in one call, so that opening a day's first record waits
    /// for the library once, not twice, while route work holds it.
    public func startJournalTravelDayWithSnapshot(tripID: UUID, day: TripRecallDay) throws -> (JournalWorkspace, JournalSnapshot) {
        try journalTransaction { (try readOrStartTravelJournal(tripID: tripID, day: day), try readJournals()) }
    }

    // Caller owns the transaction, including multi-day editorial edits.
    func readOrStartTravelJournal(tripID: UUID, day: TripRecallDay) throws -> JournalWorkspace {
        guard day.id.hasPrefix("travel:") else { return try readOrStartCivilJournal(tripID: tripID, day: day.id) }
        if let existing = try readJournals().days.first(where: { $0.tripID == tripID && $0.day == day.id }) {
            return try readJournalWorkspace(existing.id)
        }
        guard let trip = try currentTrip(id: tripID)?.trip,
              let zoneID = day.localTimeZoneID, TimeZone(identifier: zoneID) != nil,
              let localDate = day.civilDay, day.interval.duration > 0, day.interval.duration <= 72 * 3600,
              day.interval.start <= trip.end, day.interval.end > trip.start,
              day.id == "travel:\(Int(day.interval.start.timeIntervalSince1970))",
              day.transitions.allSatisfy({ day.contains($0.time) && TimeZone(identifier: $0.fromTimeZoneID) != nil && TimeZone(identifier: $0.toTimeZoneID) != nil }) else {
            throw JournalError.invalid(String(localized: "현지 시간대와 여행 일차 범위를 다시 확인하세요."))
        }
        _ = try CivilDay.interval(localDate, zoneID: zoneID)
        let scope = JournalTravelDayScope(interval: day.interval, localDate: localDate, initialTimeZoneID: zoneID, transitions: day.transitions)
        let sources = try journalSources(tripID: tripID, day: day.id, zoneID: zoneID, travelScope: scope)
        let record = JournalDay(id: UUID(), tripID: tripID, day: day.id, timeZoneID: zoneID, createdAt: Date(), travelScope: scope)
        try database.insert(record, id: record.id, kind: "journalDay")
        let notebook = try episodeStarterNotebook(tripID: tripID, sources: sources)
        _ = try persistJournal(journalID: record.id, previous: nil, title: "\(trip.title) · \(day.number)일차 · \(localDate)",
            narrative: "", photoIDs: sources.photos.map(\.photoID), knowledgeIDs: sources.knowledge.map(\.id),
            visitIDs: sources.visits.map(\.id), routeIDs: notebook?.routeIDs ?? sources.routes?.map(\.id), sources: sources,
            sourceSignature: try journalSourceSignature(sources), cells: notebook?.cells, origin: .starter, restoredFrom: nil)
        return try readJournalWorkspace(record.id)
    }

    @discardableResult public func startJournalDay(tripID: UUID, day: String) throws -> JournalWorkspace {
        try journalTransaction { try readOrStartCivilJournal(tripID: tripID, day: day) }
    }

    // Caller owns the write transaction.
    func readOrStartCivilJournal(tripID: UUID, day: String) throws -> JournalWorkspace {
        if let existing = try readJournals().days.first(where: { $0.tripID == tripID && $0.day == day }) { return try readJournalWorkspace(existing.id) }
        guard let trip = try currentTrip(id: tripID)?.trip else { throw JournalError.invalid(String(localized: "이 보관함의 여행을 선택하세요.")) }
        let sources = try journalSources(tripID: tripID, day: day, zoneID: trip.timeZoneID)
        let record = JournalDay(id: UUID(), tripID: tripID, day: day, timeZoneID: trip.timeZoneID, createdAt: Date())
        try database.insert(record, id: record.id, kind: "journalDay")
        let notebook = try episodeStarterNotebook(tripID: tripID, sources: sources)
        _ = try persistJournal(journalID: record.id, previous: nil, title: "\(trip.title) · \(day)", narrative: "", photoIDs: sources.photos.map(\.photoID),
            knowledgeIDs: sources.knowledge.map(\.id), visitIDs: sources.visits.map(\.id), routeIDs: notebook?.routeIDs ?? sources.routes?.map(\.id), sources: sources,
            sourceSignature: try journalSourceSignature(sources), cells: notebook?.cells, origin: .starter, restoredFrom: nil)
        return try readJournalWorkspace(record.id)
    }
    @discardableResult public func saveJournalDay(journalID: UUID, expectedRevisionID: UUID, title: String, narrative: String,
        photoIDs: [UUID], knowledgeIDs: [UUID], visitIDs: [UUID], routeIDs: [UUID]? = nil, addingAIReviewIDs: [UUID] = []) throws -> JournalRevision {
        try journalTransaction {
            let state = try readJournals()
            guard let previous = state.revision(for: journalID), state.days.contains(where: { $0.id == journalID }) else { throw JournalError.invalid(String(localized: "하루 기록을 찾을 수 없습니다.")) }
            guard previous.id == expectedRevisionID else { throw JournalError.changed }
            guard previous.cells == nil || narrative == previous.narrative else {
                throw JournalError.invalid(String(localized: "이 기록은 일정에서 본문을 수정하세요. 저장된 메모와 사진 배치를 유지합니다."))
            }
            guard addingAIReviewIDs.count <= 8, Set(addingAIReviewIDs).count == addingAIReviewIDs.count else { throw AIJournalError.invalidScope(String(localized: "추가할 검토 초안을 중복 없이 8개 이하로 선택하세요.")) }
            var aiReferences = previous.aiReferences ?? []
            for id in addingAIReviewIDs {
                let preview = try readAIJournalAppend(journalID: journalID, reviewID: id)
                guard preview.expectedJournalRevisionID == expectedRevisionID else { throw AIJournalError.staleInput }
                if !aiReferences.contains(where: { $0.humanReviewID == id }) { aiReferences.append(preview.reference) }
            }
            return try persistJournal(journalID: journalID, previous: previous.id, title: title, narrative: narrative, photoIDs: photoIDs,
                knowledgeIDs: knowledgeIDs, visitIDs: visitIDs, routeIDs: routeIDs ?? previous.routeIDs, sources: previous.sources,
                sourceSignature: previous.sourceSignature, aiReferences: aiReferences.isEmpty ? previous.aiReferences : aiReferences, cells:previous.cells, origin: .humanEdit, restoredFrom: nil,
                chapterReferences: previous.chapterReferences)
        }
    }
    @discardableResult public func restoreJournalRevision(revisionID: UUID, expectedRevisionID: UUID) throws -> JournalRevision {
        try journalTransaction {
            let state = try readJournals()
            guard let target = state.revisions.first(where: { $0.id == revisionID }), let current = state.revision(for: target.journalID),
                  state.days.contains(where: { $0.id == target.journalID }) else { throw JournalError.invalid(String(localized: "복원할 기록을 찾을 수 없습니다.")) }
            guard current.id == expectedRevisionID else { throw JournalError.changed }
            return try persistJournal(journalID: target.journalID, previous: current.id, title: target.title, narrative: target.narrative, photoIDs: target.photoIDs,
                knowledgeIDs: target.knowledgeIDs, visitIDs: target.visitIDs, routeIDs: target.routeIDs, sources: target.sources,
                sourceSignature: target.sourceSignature, aiReferences: target.aiReferences, cells:target.cells, origin: .restore, restoredFrom: target.id,
                chapterReferences: target.chapterReferences)
        }
    }
    func persistJournal(journalID: UUID, previous: UUID?, title: String, narrative: String, photoIDs: [UUID], knowledgeIDs: [UUID], visitIDs: [UUID], routeIDs: [UUID]?,
        sources: JournalSources, sourceSignature: String?, aiReferences: [JournalAIReference]? = nil, cells: [JournalCell]? = nil, origin: JournalRevision.Origin, restoredFrom: UUID?,
        chapterReferences: [JournalChapterAIReference]? = nil) throws -> JournalRevision {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 1600, narrative.utf8.count <= 1_048_576,
              validJournalSelection(photoIDs, in: sources.photos.map(\.photoID)), validJournalSelection(knowledgeIDs, in: sources.knowledge.map(\.id)),
              validJournalSelection(visitIDs, in: sources.visits.map(\.id)), validJournalSelection(routeIDs ?? [], in: sources.routes?.map(\.id) ?? []), try JSONEncoder().encode(sources).count <= 4 * 1024 * 1024 else {
            throw JournalError.invalid(String(localized: "제목·본문 길이를 확인하고 이 하루 기록에 보관된 근거만 선택하세요."))
        }
        if let cells {
            let notebook=try JournalNotebook(cells:cells);try notebook.validate(in:sources)
            guard Set(cells.compactMap(\.chapterReviewID)).isSubset(of: Set((chapterReferences ?? []).map(\.humanReviewID))) else {
                throw JournalError.invalid(String(localized: "사진 묶음 제안의 검토 출처를 확인할 수 없습니다."))
            }
            guard notebook.photoIDs==photoIDs,notebook.knowledgeIDs==knowledgeIDs,notebook.visitIDs==visitIDs,notebook.routeIDs==(routeIDs ?? []),
                  try JSONEncoder().encode(notebook).count<=2*1024*1024 else {throw JournalError.invalid(String(localized: "글·사진 묶음과 기록의 자료가 맞지 않습니다. 일정에서 다시 저장하세요."))}
        }
        let revision = JournalRevision(id: UUID(), journalID: journalID, title: title, narrative: narrative, photoIDs: photoIDs, knowledgeIDs: knowledgeIDs,
            visitIDs: visitIDs, routeIDs: routeIDs, sources: sources, sourceSignature: sourceSignature, aiReferences: aiReferences, cells:cells, origin: origin, createdAt: Date(), supersedesID: previous, restoredFromID: restoredFrom)
        var retained = revision; retained.chapterReferences = chapterReferences
        try database.insert(retained, id: retained.id, kind: "journalRevision"); return retained
    }
    private func validJournalSelection(_ selected: [UUID], in available: [UUID]) -> Bool {
        Set(selected).count == selected.count && Set(selected).isSubset(of: Set(available))
    }
    func journalTransaction<T>(_ operation: () throws -> T) throws -> T {
        try database.execute("BEGIN IMMEDIATE")
        do { let result = try operation(); try database.execute("COMMIT"); return result }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
}
