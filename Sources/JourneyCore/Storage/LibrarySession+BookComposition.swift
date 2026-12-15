import Foundation

extension LibrarySession {
    /// Append order comes from the database, never a potentially changed system clock.
    public func bookCompositionHistory(tripID: UUID) throws -> [BookCompositionRevision] {
        try database.entities("bookCompositionRevision", as: BookCompositionRevision.self).filter { $0.tripID == tripID }
    }

    /// `days` lets the composition keep trip days that have photos but no saved record (see `bookJournals`).
    @discardableResult public func saveBookComposition(tripID: UUID, expectedRevisionID: UUID?, composition: BookComposition,
                                                       days: [TripRecallDay] = []) throws -> BookCompositionRevision {
        try journalTransaction { try persistBookComposition(tripID: tripID, expectedRevisionID: expectedRevisionID, composition: composition, days: days) }
    }

    /// Restores values by appending a new revision; never rewinds history or changes journals/media.
    @discardableResult public func restoreBookComposition(tripID: UUID, expectedRevisionID: UUID, revisionID: UUID,
                                                          days: [TripRecallDay] = []) throws -> BookCompositionRevision {
        try Task.checkCancellation()
        return try journalTransaction {
            guard let target = try bookCompositionHistory(tripID: tripID).first(where: { $0.id == revisionID }) else {
                throw BookExportError.invalid(String(localized: "이 여행의 저장한 책 구성을 찾을 수 없습니다. 저장 이력을 다시 확인하세요."))
            }
            try Task.checkCancellation()
            // Days that were drafts then and have a saved record now are simply not in the restored order.
            let available = Set(try readBookJournals(tripID: tripID, days: days).days.map(\.id))
            let value = target.composition
            let kept = value.orderedJournalIDs.filter(available.contains)
            let restored = try BookComposition(title: value.title, layout: value.layout, includesMap: value.includesMap, orderedJournalIDs: kept,
                selectedJournalIDs: value.selectedJournalIDs.intersection(kept), captions: value.captions.filter { kept.contains($0.journalID) })
            return try persistBookComposition(tripID: tripID, expectedRevisionID: expectedRevisionID, composition: restored, days: days)
        }
    }

    private func persistBookComposition(tripID: UUID, expectedRevisionID: UUID?, composition: BookComposition, days: [TripRecallDay]) throws -> BookCompositionRevision {
        guard try (currentTrip(id: tripID) != nil) else {
            throw BookExportError.invalid(String(localized: "이 보관함의 여행을 선택하세요."))
        }
        let current = try bookCompositionHistory(tripID: tripID).last
        guard current?.id == expectedRevisionID else {
            throw BookExportError.invalid(String(localized: "책이 다른 곳에서 바뀌었습니다. 편집 내용은 이 창에 남아 있습니다. 책 만들기를 닫았다 다시 여세요."))
        }
        let state = try readBookJournals(tripID: tripID, days: days)
        let available = Set(state.days.filter { $0.tripID == tripID }.map(\.id))
        guard Set(composition.orderedJournalIDs).isSubset(of: available) else {
            throw BookExportError.invalid(String(localized: "이 여행의 하루만 책에 연결할 수 있습니다. 책을 닫았다 다시 여세요."))
        }
        try validateBookCaptions(composition.captions, tripID: tripID, journals: state)
        if let current, current.composition == composition { return current }
        let revision = BookCompositionRevision(id: UUID(), tripID: tripID, composition: composition, createdAt: Date(), supersedesID: current?.id)
        try database.insert(revision, id: revision.id, kind: "bookCompositionRevision")
        return revision
    }

    func validateBookCaptions(_ captions: [BookPhotoCaption], tripID: UUID, journals: JournalSnapshot) throws {
        guard captions.count <= BookSnapshot.photoLimit, Set(captions.map(\.id)).count == captions.count else { throw BookExportError.limit }
        let available = Set(journals.days.filter { $0.tripID == tripID }.map(\.id))
        let needed = Set(captions.map(\.journalID))
        var knownPhotos: [UUID: Set<UUID>] = [:]
        for revision in journals.revisions where needed.contains(revision.journalID) {
            knownPhotos[revision.journalID, default: []].formUnion(revision.photoIDs)
        }
        guard captions.allSatisfy({ available.contains($0.journalID) && knownPhotos[$0.journalID]?.contains($0.photoID) == true }) else {
            throw BookExportError.invalid(String(localized: "사진 설명은 이 여행의 저장한 하루 기록에 담긴 사진에만 연결할 수 있습니다."))
        }
    }
}
