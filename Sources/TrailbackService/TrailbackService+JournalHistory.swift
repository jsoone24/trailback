import Foundation
import JourneyCore

/// 사진 묶음 처음대로 되돌리기 and 원래대로 복원 (`RecallDayTimelineView.realign`, `restoreMenu`).
struct JournalRealignParams: Decodable { let tripID: UUID; let day: String; let expectedRevisionID: UUID? }
struct RestorePointsParams: Decodable {
    let tripID: UUID; let day: String
    /// The record this spell of writing began from (the revision the editor opened at): offered as 이번 편집을 시작하기 전.
    let sessionStartRevisionID: UUID?
}
struct RestorePointInfo: Encodable, Sendable {
    let revisionID: UUID
    /// first (처음 상태), beforeSession (이번 편집을 시작하기 전) or saved.
    let role: String
    let createdAt: Date
    /// "오늘 14:32", and how it was made ("직접 편집").
    let timeText: String
    let origin: String
    /// The menu's line for it.
    let title: String
}
struct RestorePointsResult: Encodable, Sendable {
    /// The record the day has now.
    let currentRevisionID: UUID?
    /// Earlier records, newest first, without the current one.
    let points: [RestorePointInfo]
}
struct JournalRestoreParams: Decodable { let tripID: UUID; let day: String; let revisionID: UUID; let expectedRevisionID: UUID }
struct JournalRestored: Encodable, Sendable { let journalID: UUID; let revisionID: UUID }

extension TrailbackService {
    /// The day's photo blocks are rebuilt from the app's own grouping in capture order; blocks the owner made come apart
    /// (one with writing stays as a memo). Photo times, places and routes are not touched. Undoable (edit.undo).
    func realignJournal(_ input: JournalRealignParams) async throws -> JournalEditResult {
        let session = try openSession()
        let trip = try await loadTrip(input.tripID, reloading: false)
        let day = try self.day(input.day, of: trip)
        let workspace = try await session.startJournalTravelDay(tripID: input.tripID, day: day)
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        let records = Dictionary(snapshot.photos.map { ($0.id, $0.metadata) }, uniquingKeysWith: { first, _ in first })
        let photoIDs = workspace.revision.photoIDs
        let timeline = JournalTimeline.cells(photoIDs: photoIDs, zoneID: workspace.day.timeZoneID, workspace: trip.workspace,
                                             metadata: { records[$0] }, zoneDays: trip.days)
        return try await editJournal(tripID: input.tripID, dayID: input.day, expected: input.expectedRevisionID, cellID: nil,
                                     name: String(localized: "사진 묶음 처음대로 되돌리기")) { notebook, _ in
            notebook = try JournalNotebook.itineraryReset(notebook.cells, timeline: timeline, photoIDs: photoIDs)
        }
    }

    private static func originWords(_ value: JournalRevision.Origin) -> String {
        switch value {
        case .starter: String(localized: "자료를 모아 시작")
        case .humanEdit: String(localized: "직접 편집")
        case .restore: String(localized: "이전 기록 복원")
        case .sourceRefresh: String(localized: "새 자료 반영")
        }
    }

    func journalRestorePoints(_ input: RestorePointsParams) async throws -> RestorePointsResult {
        let session = try openSession()
        let trip = try await loadTrip(input.tripID, reloading: false)
        let day = try self.day(input.day, of: trip)
        let state = try await session.journalSnapshot()
        guard let record = state.days.first(where: { $0.tripID == input.tripID && $0.day == day.id }),
              let current = state.revision(for: record.id) else { return RestorePointsResult(currentRevisionID: nil, points: []) }
        let workspace = try await session.journalWorkspace(journalID: record.id)
        let revisions = Dictionary(workspace.history.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let now = Date()
        let points = JournalRestorePoints.select(
            history: workspace.history.map { .init(id: $0.id, createdAt: $0.createdAt, isEdit: $0.origin == .humanEdit) },
            currentID: current.id, sessionStartID: input.sessionStartRevisionID
        ).compactMap { point -> RestorePointInfo? in
            guard let revision = revisions[point.id] else { return nil }
            let time = JournalRestorePoints.timeText(revision.createdAt, now: now), origin = Self.originWords(revision.origin)
            let role: String, title: String
            switch point.role {
            case .first: role = "first"; title = String(localized: "처음 상태 · \(String(describing: time))")
            case .beforeSession: role = "beforeSession"; title = String(localized: "이번 편집을 시작하기 전 · \(String(describing: time))")
            case .saved: role = "saved"; title = "\(time) · \(origin)"
            }
            return RestorePointInfo(revisionID: revision.id, role: role, createdAt: revision.createdAt, timeText: time, origin: origin, title: title)
        }
        return RestorePointsResult(currentRevisionID: current.id, points: points)
    }

    /// Puts an earlier saved record back as the day's newest; the ones saved since stay in the history.
    func restoreJournal(_ input: JournalRestoreParams) async throws -> JournalRestored {
        let session = try openSession()
        let trip = try await loadTrip(input.tripID, reloading: false)
        guard !trip.workspace.isHistorical else {
            throw ServiceError(kind: "readOnly", message: String(localized: "지난 분석의 여행에는 기록을 쓸 수 없습니다."))
        }
        let restored = try await session.restoreJournalRevision(revisionID: input.revisionID, expectedRevisionID: input.expectedRevisionID)
        if let state = try? await session.journalSnapshot() { opened[input.tripID]?.journalDays = state.writtenDays(tripID: input.tripID) }
        return JournalRestored(journalID: restored.journalID, revisionID: restored.id)
    }
}
