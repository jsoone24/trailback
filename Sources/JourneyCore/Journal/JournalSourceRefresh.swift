import Foundation

public struct JournalSourceRefresh: Identifiable, Sendable {
    public var id: UUID { journalID }
    public let journalID: UUID
    public let expectedRevisionID: UUID
    public let sourceSignature: String
    public let currentSources: JournalSources
    public let day: JournalDay
    public let routeAttachments: [JournalRouteAttachmentGroup]
    public var arrivalGroups: [JournalArrivalGroup] = []
    public let retainedReferenceCount: Int
}

enum JournalSourceMerge {
    static func preservingSelected<T: Identifiable>(_ old: [T], fresh: [T], selected: [T.ID]) -> [T] {
        let ids = Set(selected)
        return old.filter { ids.contains($0.id) } + fresh.filter { !ids.contains($0.id) }
    }
    static func retainedCount(_ revision: JournalRevision, current: JournalSources?) -> Int {
        different(revision.sources.photos, fresh: current?.photos ?? [], selected: revision.photoIDs)
        + different(revision.sources.knowledge, fresh: current?.knowledge ?? [], selected: revision.knowledgeIDs)
        + different(revision.sources.visits, fresh: current?.visits ?? [], selected: revision.visitIDs)
        + different(revision.sources.routes ?? [], fresh: current?.routes ?? [], selected: revision.routeIDs ?? [])
    }
    private static func different<T: Identifiable & Equatable>(_ old: [T], fresh: [T], selected: [T.ID]) -> Int {
        let selectedIDs = Set(selected), current = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        return old.filter { selectedIDs.contains($0.id) && current[$0.id] != $0 }.count
    }
}
