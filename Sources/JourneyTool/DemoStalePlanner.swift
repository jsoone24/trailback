import Foundation
import JourneyCore

/// A reproducible saved-plan/current-trip mismatch, with no photos or observations.
enum DemoStalePlanner {
    static func make(at root: URL, dstGap: Bool = false) async throws {
        guard !FileManager.default.fileExists(atPath: root.path) else { throw JourneyTool.ToolError.existingDestination }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = try LibrarySession.create(at: root.appendingPathComponent("Demo.journeylibrary"), title: "Synthetic Changed Planner")
        let iso = ISO8601DateFormatter()
        if dstGap {
            let old = try await library.saveTrip(title: "합성 서머타임 이전 계획", start: iso.date(from: "2026-01-04T00:00:00Z")!,
                end: iso.date(from: "2026-01-05T23:59:59Z")!, timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
            _ = try await library.saveItinerary(tripID: old.trip.id, expectedRevisionID: nil, items: [
                ItineraryItemDraft(day: "2026-01-04", kind: .note, title: "합성 시간을 정하지 않은 메모"),
                ItineraryItemDraft(day: "2026-01-04", kind: .place, title: "합성 존재하지 않는 시각 검증", start: iso.date(from: "2026-01-04T02:30:00Z")!,
                    end: iso.date(from: "2026-01-04T04:00:00Z")!, notes: "합성 시각입니다. 실제 영업이나 예약을 확인한 기록이 아닙니다.")
            ])
            _ = try await library.saveTrip(id: old.trip.id, title: "합성 서머타임 이동 검증", start: iso.date(from: "2026-03-08T00:00:00-05:00")!,
                end: iso.date(from: "2026-03-09T23:59:59-04:00")!, timeZoneID: "America/New_York", photoIDs: [], evidenceSourceIDs: [])
            guard !(try await library.previewItineraryCalendarMove(tripID: old.trip.id)).canApply else { throw ItineraryError.changed }
            print("Synthetic DST-gap move; two items; no photos/observations")
            print(library.url.path)
            return
        }
        let old = try await library.saveTrip(title: "합성 이전 계획", start: iso.date(from: "2026-06-14T00:00:00+09:00")!,
            end: iso.date(from: "2026-06-16T23:59:59+09:00")!, timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: [])
        let plan = try await library.saveItinerary(tripID: old.trip.id, expectedRevisionID: nil, items: [
            ItineraryItemDraft(day: "2026-06-14", kind: .note, title: "합성 보존할 첫날 메모", notes: "날짜를 바꾸기 전에 직접 저장한 합성 계획입니다. 실제 여행의 의도가 아닙니다."),
            ItineraryItemDraft(day: "2026-06-15", kind: .transport, title: "합성 보존할 야간 이동", start: iso.date(from: "2026-06-15T23:00:00+09:00")!,
                end: iso.date(from: "2026-06-16T01:00:00+09:00")!, notes: "실제 운행이나 예약을 확인한 기록이 아닙니다.")
        ])
        _ = try await library.saveTrip(id: old.trip.id, title: "합성 변경한 여행", start: iso.date(from: "2026-09-01T00:00:00-04:00")!,
            end: iso.date(from: "2026-09-03T23:59:59-04:00")!, timeZoneID: "America/New_York", photoIDs: [], evidenceSourceIDs: [])
        let workspace = try await library.itineraryWorkspace(tripID: old.trip.id)
        guard workspace.isTripStale, workspace.history.count == 1, workspace.revision?.id == plan.id else { throw ItineraryError.invalid("합성 계획의 보존 이력을 확인하지 못했습니다.") }
        print("Saved calendar: 2026-06-14…11 Asia/Seoul; current trip: 2026-09-01…03 America/New_York")
        print("Two trip revisions; one unchanged plan revision; two authored items; no photos/observations")
        print(library.url.path)
    }
}
