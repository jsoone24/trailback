import Foundation

extension LibrarySession {
    public func itineraryWorkspace(tripID: UUID) throws -> ItineraryWorkspace {
        try database.execute("BEGIN DEFERRED")
        do { let result = try readItineraryWorkspace(tripID); try database.execute("COMMIT"); return result }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    public func previewItineraryCalendarMove(tripID: UUID) throws -> ItineraryCalendarMove {
        try ItineraryCalendarMove(workspace: itineraryWorkspace(tripID: tripID))
    }
    private func readItineraries() throws -> [ItineraryRevision] { try database.entities("itineraryRevision", as: ItineraryRevision.self) }
    func readItineraryWorkspace(_ id: UUID) throws -> ItineraryWorkspace {
        guard let trip = try currentTrip(id: id) else { throw ItineraryError.invalid(String(localized: "이 보관함의 여행을 선택하세요.")) }
        let history = try readItineraries().filter { $0.tripID == id }, current = history.last
        let knowledge = try readKnowledge().items(includeArchived: true)
        let stale = Set((current?.items ?? []).flatMap(\.knowledgeSources).filter { source in
            guard let entry = knowledge.first(where: { $0.id == source.id }) else { return true }
            return entry.revision.id != source.revisionID || entry.revision.archived || entry.revision.tripID != id
        }.map(\.id)).sorted { $0.uuidString < $1.uuidString }
        return ItineraryWorkspace(tripRevision: trip, revision: current, history: history,
            isTripStale: current.map { $0.tripRevisionID != trip.id } ?? false, staleResearchIDs: stale)
    }
    @discardableResult public func saveItinerary(tripID: UUID, expectedRevisionID: UUID?, items: [ItineraryItemDraft],
        preservingCalendarOf: UUID? = nil, expectedTripRevisionID: UUID? = nil) throws -> ItineraryRevision {
        try itineraryTransaction {
            try saveItineraryRecord(tripID: tripID, expectedRevisionID: expectedRevisionID, items: items,
                preservingCalendarOf: preservingCalendarOf, expectedTripRevisionID: expectedTripRevisionID)
        }
    }
    /// Caller owns the write transaction; all planner entry points share these validations.
    func saveItineraryRecord(tripID: UUID, expectedRevisionID: UUID?, items: [ItineraryItemDraft],
        preservingCalendarOf: UUID? = nil, expectedTripRevisionID: UUID? = nil, preservingUnchangedItems: Bool = false) throws -> ItineraryRevision {
        let workspace = try readItineraryWorkspace(tripID), currentTrip = workspace.tripRevision.trip
        guard workspace.revision?.id == expectedRevisionID else { throw ItineraryError.changed }
        if let expectedTripRevisionID, workspace.tripRevision.id != expectedTripRevisionID { throw ItineraryError.changed }
        let basis: ItineraryRevision?
        if let preservingCalendarOf {
            guard let saved = workspace.revision, saved.id == preservingCalendarOf else { throw ItineraryError.changed }
            basis = saved
        } else { basis = nil }
        let trip = TravelTrip(id: currentTrip.id, title: basis?.tripTitle ?? currentTrip.title, start: basis?.tripStart ?? currentTrip.start,
            end: basis?.tripEnd ?? currentTrip.end, timeZoneID: basis?.timeZoneID ?? currentTrip.timeZoneID,
            photoIDs: currentTrip.photoIDs, evidenceSourceIDs: currentTrip.evidenceSourceIDs)
        guard items.count <= 2000, Set(items.map(\.id)).count == items.count else { throw ItineraryError.invalid(String(localized: "일정은 중복 없이 최대 2,000개까지 저장할 수 있습니다.")) }
        let research = try readKnowledge().items(tripID: tripID)
        let preserved: [UUID: ItineraryItem] = preservingUnchangedItems
            ? Dictionary(uniqueKeysWithValues: (workspace.revision?.items ?? []).map { ($0.id, $0) }) : [:]
        let saved = try items.map { draft -> ItineraryItem in
            if let previous = preserved[draft.id], previous.draft == draft { return previous }
            return try validateItineraryItem(draft, trip: trip, research: research)
        }
        let revision = ItineraryRevision(id: UUID(), tripID: tripID, tripRevisionID: basis?.tripRevisionID ?? workspace.tripRevision.id, tripTitle: trip.title,
            tripStart: trip.start, tripEnd: trip.end, timeZoneID: trip.timeZoneID, items: saved, origin: .humanEdit,
            createdAt: Date(), supersedesID: workspace.revision?.id, restoredFromID: nil)
        try persistItinerary(revision); return revision
    }
    @discardableResult public func restoreItineraryRevision(revisionID: UUID, expectedRevisionID: UUID) throws -> ItineraryRevision {
        try itineraryTransaction {
            guard let target = try readItineraries().first(where: { $0.id == revisionID }) else { throw ItineraryError.invalid(String(localized: "복원할 계획을 찾을 수 없습니다.")) }
            let workspace = try readItineraryWorkspace(target.tripID)
            guard workspace.revision?.id == expectedRevisionID else { throw ItineraryError.changed }
            let revision = ItineraryRevision(id: UUID(), tripID: target.tripID, tripRevisionID: target.tripRevisionID, tripTitle: target.tripTitle,
                tripStart: target.tripStart, tripEnd: target.tripEnd, timeZoneID: target.timeZoneID, items: target.items, origin: .restore,
                createdAt: Date(), supersedesID: expectedRevisionID, restoredFromID: target.id)
            try persistItinerary(revision); return revision
        }
    }
    /// Rebuild inside the write transaction; the UI's proposal never supplies writable item bytes.
    @discardableResult public func moveItineraryCalendar(tripID: UUID, expectedRevisionID: UUID, expectedTripRevisionID: UUID) throws -> ItineraryRevision {
        try itineraryTransaction {
            let workspace = try readItineraryWorkspace(tripID)
            guard workspace.revision?.id == expectedRevisionID, workspace.tripRevision.id == expectedTripRevisionID else { throw ItineraryError.changed }
            let proposal = try ItineraryCalendarMove(workspace: workspace)
            guard proposal.canApply else { throw ItineraryError.invalid(String(localized: "옮길 수 없는 일정이 있습니다. 미리보기의 날짜·시간을 확인하세요.")) }
            let trip = workspace.tripRevision.trip
            let items = try proposal.entries.map { row -> ItineraryItem in
                guard let moved = row.after else { throw ItineraryError.changed }
                return ItineraryItem(draft: try validateItineraryDraft(moved, trip: trip), knowledgeSources: row.before.knowledgeSources)
            }
            let revision = ItineraryRevision(id: UUID(), tripID: tripID, tripRevisionID: workspace.tripRevision.id, tripTitle: trip.title,
                tripStart: trip.start, tripEnd: trip.end, timeZoneID: trip.timeZoneID, items: items, origin: .calendarMove,
                createdAt: Date(), supersedesID: expectedRevisionID, restoredFromID: nil)
            try persistItinerary(revision); return revision
        }
    }
    private func validateItineraryItem(_ value: ItineraryItemDraft, trip: TravelTrip, research: [KnowledgeEntry]) throws -> ItineraryItem {
        let draft = try validateItineraryDraft(value, trip: trip)
        let references = try draft.knowledgeIDs.map { id -> ItineraryKnowledgeSource in
            guard let entry = research.first(where: { $0.id == id }) else { throw ItineraryError.invalid(String(localized: "‘보관’ 상태가 아닌, 이 여행에 연결된 조사 자료를 선택하세요.")) }
            return ItineraryKnowledgeSource(itemID: entry.id, revisionID: entry.revision.id, title: entry.revision.title,
                classification: entry.revision.classification, place: entry.revision.place, sourceURL: entry.capture.sourceURL)
        }
        return ItineraryItem(draft: draft, knowledgeSources: references)
    }
    private func validateItineraryDraft(_ value: ItineraryItemDraft, trip: TravelTrip) throws -> ItineraryItemDraft {
        var draft = value; draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let day = try CivilDay.interval(draft.day, zoneID: trip.timeZoneID)
        guard day.start <= trip.end, day.end > trip.start else { throw ItineraryError.invalid(String(localized: "일정 날짜는 이 여행 기간 안에서 선택하세요.")) }
        guard !draft.title.isEmpty, draft.title.utf8.count <= 1600, draft.place.utf8.count <= 1600, draft.notes.utf8.count <= 1_048_576,
              draft.knowledgeIDs.count <= 50, Set(draft.knowledgeIDs).count == draft.knowledgeIDs.count else {
            throw ItineraryError.invalid(String(localized: "제목·장소·메모 길이를 확인하고 관련 자료는 중복 없이 50개 이하로 선택하세요."))
        }
        if let coordinate = draft.coordinate { _ = try GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude) }
        switch (draft.start, draft.end) {
        case (nil, nil): break
        case let (.some(start), .some(end)):
            guard start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite, start < end,
                  start >= day.start, start < day.end, start >= trip.start, end <= trip.end else {
                throw ItineraryError.invalid(String(localized: "시작은 선택한 날짜 안에서, 종료는 시작 이후 여행 기간 안에서 정하세요."))
            }
        default: throw ItineraryError.invalid(String(localized: "시간을 정하려면 시작과 종료를 모두 입력하세요. 미정 일정은 시간을 비워두세요."))
        }
        return draft
    }
    private func persistItinerary(_ revision: ItineraryRevision) throws {
        guard try JSONEncoder().encode(revision).count <= 4 * 1024 * 1024 else { throw ItineraryError.invalid(String(localized: "계획 전체가 너무 큽니다. 메모나 연결 자료를 줄여주세요.")) }
        try database.insert(revision, id: revision.id, kind: "itineraryRevision")
    }
    func itineraryTransaction<T>(_ operation: () throws -> T) throws -> T {
        try database.execute("BEGIN IMMEDIATE")
        do { let result = try operation(); try database.execute("COMMIT"); return result }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
}
