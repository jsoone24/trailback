import Foundation
import JourneyCore

/// Authored overlap cases for native resolution UI; no personal media or observed visits.
enum DemoPlannerConflicts {
    static func make(at root: URL) async throws {
        guard !FileManager.default.fileExists(atPath: root.path) else { throw JourneyTool.ToolError.existingDestination }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = try LibrarySession.create(at: root.appendingPathComponent("Demo.journeylibrary"), title: "합성 시간 겹침 검증")
        let iso = ISO8601DateFormatter()
        func date(_ value: String) throws -> Date {
            guard let date = iso.date(from: value) else { throw ItineraryError.invalid("합성 시각을 읽지 못했습니다.") }
            return date
        }
        let trip = try await library.saveTrip(title: "합성 시간 겹침 검증", start: date("2026-06-14T00:00:00+09:00"),
            end: date("2026-06-16T23:59:59+09:00"), timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: [])
        let items = [
            ItineraryItemDraft(day: "2026-06-15", kind: .place, title: "합성 전시 관람", start: try date("2026-06-15T10:00:00+09:00"), end: try date("2026-06-15T11:00:00+09:00")),
            ItineraryItemDraft(day: "2026-06-15", kind: .reservation, title: "합성 점심 대안", start: try date("2026-06-15T10:30:00+09:00"), end: try date("2026-06-15T11:30:00+09:00"), isOptional: true),
            ItineraryItemDraft(day: "2026-06-15", kind: .transport, title: "합성 야간 이동", start: try date("2026-06-15T23:00:00+09:00"), end: try date("2026-06-16T01:00:00+09:00")),
            ItineraryItemDraft(day: "2026-06-16", kind: .reservation, title: "합성 늦은 체크인 · 긴 제목과 다른 날짜의 일정도 편집할 때 원래 내용을 유지하는지 확인하는 합성 항목", start: try date("2026-06-16T00:30:00+09:00"), end: try date("2026-06-16T02:00:00+09:00"), notes: "직접 작성한 합성 검증 메모입니다. 실제 예약이나 방문을 뜻하지 않습니다.")
        ]
        _ = try await library.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: items)
        guard ItineraryChecks.assess(items).overlaps.count == 2 else { throw ItineraryError.invalid("합성 겹침 두 건을 확인하지 못했습니다.") }
        print("Four authored items; two overlaps, including optional and overnight cases; no photos/observations")
        print(library.url.path)
    }
}
