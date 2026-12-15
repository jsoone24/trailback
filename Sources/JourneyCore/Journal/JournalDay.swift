import Foundation

public struct JournalDay: Identifiable, Codable, Sendable {
    public let id: UUID
    public let tripID: UUID
    public let day: String
    public let timeZoneID: String
    public let createdAt: Date
    public var travelScope: JournalTravelDayScope? = nil
    public var displayDate: String { travelScope?.localDate ?? day }
    public var chronologicalStart: Date { travelScope?.interval.start ?? (try? CivilDay.interval(day, zoneID: timeZoneID).start) ?? createdAt }
    public func displayTimeZoneID(at time: Date) -> String {
        travelScope?.transitions.last(where: { $0.time <= time })?.toTimeZoneID ?? timeZoneID
    }
}

public struct JournalKnowledgeSource: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID { itemID }
    public let itemID: UUID
    public let revisionID: UUID
    public let title: String
    public let classification: KnowledgeClassification
    public let place: String
    public let sourceURL: String?
}

public struct JournalVisitSource: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID { reference.reviewID }
    public let reference: KnowledgeVisitReference
    public let title: String
    public let start: Date
    public let end: Date
    public let coordinate: GeoCoordinate
    public let pointIDs: [UUID]
    public let method: String
}

public struct JournalSources: Codable, Equatable, Sendable {
    public let version: String
    public let tripRevisionID: UUID
    public let tripTitle: String
    public let photos: [TripPhotoMoment]
    public let knowledge: [JournalKnowledgeSource]
    public let visits: [JournalVisitSource]
    /// Optional for source-v1 journals, which remain readable without any rewrite.
    public let routes: [JournalRouteSource]?
    public var travelScope: JournalTravelDayScope? = nil

    /// The same sources without `photoIDs`.
    func leaving(_ photoIDs: Set<UUID>) -> JournalSources {
        JournalSources(version: version, tripRevisionID: tripRevisionID, tripTitle: tripTitle, photos: photos.filter { !photoIDs.contains($0.photoID) },
                       knowledge: knowledge, visits: visits, routes: routes, travelScope: travelScope)
    }
}

public struct JournalRevision: Identifiable, Codable, Sendable {
    public enum Origin: String, Codable, Sendable { case starter, humanEdit, restore, sourceRefresh }
    public let id: UUID
    public let journalID: UUID
    public let title: String
    public let narrative: String
    public let photoIDs: [UUID]
    public let knowledgeIDs: [UUID]
    /// Immutable review IDs, not a claim of sensor-observed visits.
    public let visitIDs: [UUID]
    public let routeIDs: [UUID]?
    public let sources: JournalSources
    /// Current-source baseline at explicit collection/refresh; selected historical sources can differ.
    public let sourceSignature: String?
    /// Optional for older journals. Human edits/source refresh preserve their AI provenance;
    /// restoration takes the references from the restored revision.
    public let aiReferences: [JournalAIReference]?
    /// Optional ordered editorial cells; absent in all legacy journal records.
    public let cells: [JournalCell]?
    public var chapterReferences: [JournalChapterAIReference]? = nil
    public let origin: Origin
    public let createdAt: Date
    public let supersedesID: UUID?
    public let restoredFromID: UUID?
    /// Visible editorial text. Legacy narrative is retained for history, not shown
    /// as current memory after a notebook has replaced its presentation.
    public var storyText: String {
        cells.map {cells in cells.flatMap {[$0.title,$0.text]}.filter {!$0.isEmpty}.joined(separator:"\n\n")} ?? narrative
    }
}

public struct JournalSnapshot: Sendable {
    public let days: [JournalDay]
    public let revisions: [JournalRevision]
    /// Each record's latest revision, so finding one does not walk every save of every record.
    private let latest: [UUID: JournalRevision]
    public init(days: [JournalDay], revisions: [JournalRevision]) {
        self.days = days; self.revisions = revisions
        latest = Dictionary(revisions.map { ($0.journalID, $0) }, uniquingKeysWith: { _, later in later })
    }
    public func revision(for dayID: UUID) -> JournalRevision? { latest[dayID] }
    /// The trip's days that hold the owner's own words. An opened record, its title or the photo groups
    /// laid out for it do not count.
    public func writtenDays(tripID: UUID) -> Set<String> {
        Set(days.lazy.filter { $0.tripID == tripID }.filter { day in
            guard let revision = latest[day.id] else { return false }
            if !revision.narrative.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            return (revision.cells ?? []).contains { $0.origin == .human && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }.map(\.day))
    }
    /// The snapshot once `revision` is saved after the others, as reading the library again would give it.
    public func saving(_ revision: JournalRevision) -> JournalSnapshot {
        JournalSnapshot(days: days, revisions: revisions + [revision])
    }
    /// A trip day's saved record as this snapshot holds it, without reading the library: what the
    /// itinerary shows of it, ready to write in. Its sources count as current until it is read again.
    public func savedWorkspace(tripID: UUID, day: String) -> JournalWorkspace? {
        guard let record = days.first(where: { $0.tripID == tripID && $0.day == day }),
              let revision = latest[record.id], revision.cells != nil else { return nil }
        return JournalWorkspace(day: record, revision: revision, history: revisions.filter { $0.journalID == record.id },
                                isSourceStale: false, retainedReferenceCount: 0)
    }
}

public struct JournalWorkspace: Sendable {
    public let day: JournalDay
    public let revision: JournalRevision
    public let history: [JournalRevision]
    public let isSourceStale: Bool
    public let retainedReferenceCount: Int
    /// The workspace once `revision` of the same record is saved with the same sources, without reading
    /// the library again. The count of retained references is the one last read.
    public func saving(_ revision: JournalRevision) -> JournalWorkspace? {
        guard revision.journalID == day.id, revision.sources == self.revision.sources, revision.sourceSignature == self.revision.sourceSignature else { return nil }
        return JournalWorkspace(day: day, revision: revision, history: history + [revision], isSourceStale: isSourceStale,
            retainedReferenceCount: retainedReferenceCount)
    }
}

public enum JournalError: LocalizedError {
    case invalid(String), changed
    public var errorDescription: String? {
        switch self { case .invalid(let reason): reason; case .changed: String(localized: "이 하루 기록은 다른 편집에서 바뀌었습니다. 최신 기록을 열고 다시 저장하세요.") }
    }
}
