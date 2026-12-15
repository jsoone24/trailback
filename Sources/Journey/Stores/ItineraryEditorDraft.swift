import SwiftUI
import JourneyCore

@MainActor @Observable
final class ItineraryEditorDraft: Identifiable {
    let id = UUID()
    let trip: TravelTrip
    let expectedTripRevisionID: UUID
    let preservingCalendarOf: UUID?
    let historicalSources: [ItineraryKnowledgeSource]
    var discoveryBasis: PlanningDiscoveryResult?
    var discoveryCandidateID: UUID?
    var expectedRevisionID: UUID?
    var baseItems: [ItineraryItemDraft]
    var baseline: ItineraryItemDraft
    var title: String
    var kind: ItineraryItemKind
    var place: String
    var dayDate: Date
    var usesTime: Bool
    var startDate: Date
    var endDate: Date
    var isOptional: Bool
    var notes: String
    var selectedKnowledge: Set<UUID>
    var usesCoordinate: Bool
    var latitude: String
    var longitude: String
    var plannedCoordinate: GeoCoordinate? {
        guard usesCoordinate, let lat = Double(latitude.trimmingCharacters(in: .whitespacesAndNewlines)),
              let lon = Double(longitude.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return try? GeoCoordinate(latitude: lat, longitude: lon)
    }
    var isDirty: Bool { (try? input()) != baseline }
    var validationMessage: String? {
        if let id = discoveryCandidateID, !selectedKnowledge.contains(id) { return String(localized: "찾은 자료와의 연결을 유지해야 후보 일정을 저장할 수 있습니다.") }
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(localized: "일정 제목을 입력하면 저장할 수 있습니다.") }
        if usesTime && endDate <= startDate { return String(localized: "종료는 시작 이후로 정하세요.") }
        if usesCoordinate && plannedCoordinate == nil {
            return String(localized: "지도에서 위치를 고르거나 위도(-90~90)·경도(-180~180)를 모두 입력하세요.")
        }
        return nil
    }
    init(workspace: ItineraryWorkspace, day: Date, existing: ItineraryItemDraft? = nil) {
        let basis = workspace.isTripStale ? workspace.revision : nil
        trip = workspace.editingTrip
        expectedTripRevisionID = workspace.tripRevision.id; preservingCalendarOf = basis?.id
        expectedRevisionID = workspace.revision?.id; baseItems = workspace.revision?.items.map(\.draft) ?? []
        historicalSources = workspace.revision?.items.first(where: { $0.id == existing?.id })?.knowledgeSources ?? []
        let initial = existing ?? ItineraryItemDraft(day: JournalText.day(day, zoneID: trip.timeZoneID), kind: .place, title: "")
        baseline = initial; title = initial.title; kind = initial.kind; place = initial.place
        dayDate = JournalText.date(initial.day, zoneID: trip.timeZoneID) ?? day
        let initialStart = initial.start ?? max(day, trip.start)
        usesTime = initial.start != nil; startDate = initialStart
        endDate = initial.end ?? min(initialStart.addingTimeInterval(3600), trip.end)
        isOptional = initial.isOptional; notes = initial.notes; selectedKnowledge = Set(initial.knowledgeIDs)
        usesCoordinate = initial.coordinate != nil; latitude = initial.coordinate.map { String($0.latitude) } ?? ""; longitude = initial.coordinate.map { String($0.longitude) } ?? ""
    }
    func input() throws -> ItineraryItemDraft {
        if usesCoordinate && plannedCoordinate == nil { throw ItineraryError.invalid(String(localized: "예정 장소의 위도·경도를 확인하세요.")) }
        let prior = baseline.knowledgeIDs.filter { selectedKnowledge.contains($0) }
        let added = selectedKnowledge.subtracting(prior).sorted { $0.uuidString < $1.uuidString }
        return ItineraryItemDraft(id: baseline.id, day: JournalText.day(usesTime ? startDate : dayDate, zoneID: trip.timeZoneID), kind: kind, title: title,
            place: place, coordinate: plannedCoordinate,
            start: usesTime ? startDate : nil, end: usesTime ? endDate : nil, isOptional: isOptional, notes: notes, knowledgeIDs: prior + added)
    }
    func didSave(_ revision: ItineraryRevision) {
        guard let saved = revision.items.first(where: { $0.id == baseline.id })?.draft else { return }
        baseline = saved; expectedRevisionID = revision.id; baseItems = revision.items.map(\.draft)
        title = saved.title; kind = saved.kind; place = saved.place; notes = saved.notes; isOptional = saved.isOptional
        selectedKnowledge = Set(saved.knowledgeIDs); usesTime = saved.start != nil
        if let start = saved.start { startDate = start }; if let end = saved.end { endDate = end }
        dayDate = JournalText.date(saved.day, zoneID: trip.timeZoneID) ?? dayDate
        usesCoordinate = saved.coordinate != nil; latitude = saved.coordinate.map { String($0.latitude) } ?? ""; longitude = saved.coordinate.map { String($0.longitude) } ?? ""
    }
    func choosePlannedCoordinate(_ coordinate: GeoCoordinate) {
        latitude = String(coordinate.latitude); longitude = String(coordinate.longitude); usesCoordinate = true
    }
}
