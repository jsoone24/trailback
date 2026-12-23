import Foundation
import JourneyCore

// 다른 날로 옮기기 / 원래 날로 되돌리기 (`ArchiveStore.moveItineraryPhotos`, `returnToCaptureDay`): the owner puts a photo in a day its
// time does not fall on, or takes it back. One undo step either way.
extension TrailbackService {
    /// Writes the placements (nil: back to the photo's own day); the undo puts them as they were.
    func writeDayPlacements(_ changes: [UUID: String?], tripID: UUID, name: String, note: String?) async throws -> EditResult {
        let trip = try await loadTrip(tripID, reloading: false)
        guard !trip.workspace.isHistorical else { throw ServiceError(kind: "readOnly", message: String(localized: "지난 여행 기록은 바꿀 수 없습니다.")) }
        var previous: [UUID: String?] = [:]
        for id in changes.keys { previous[id] = .some(trip.dayPlacements[id]) }
        try await openSession().placePhotosInDays(changes, tripID: tripID, decidedAt: Date())
        opened = [:]
        let token = UUID(); undoSteps[token] = (name, .dayPlacement(tripID: tripID, changes: previous))
        var result = EditResult(status: name, undoToken: token)
        result.notice = note
        return result
    }

    /// Photos dropped on `day`: each goes there (a photo taken that day goes back to it). Photos held by an owner's block of their own
    /// day's record stay there, and the notice says so.
    func moveToDay(_ input: PhotoMoveToDayParams) async throws -> EditResult {
        let trip = try await loadTrip(input.tripID, reloading: false)
        let day = try self.day(input.day, of: trip)
        guard !trip.workspace.isHistorical else { throw ServiceError(kind: "readOnly", message: String(localized: "지난 여행 기록은 바꿀 수 없습니다.")) }
        let wanted = Set(input.photoIDs)
        let moving = trip.workspace.photos.filter { wanted.contains($0.id) }
        let held = try await blockHeld(wanted, tripID: input.tripID)
        let changes = PhotoDayPlacements.changes(moving: moving, to: day, placements: trip.dayPlacements, held: held)
        let heldCount = PhotoDayPlacements.changes(moving: moving, to: day, placements: trip.dayPlacements).count - changes.count
        let note = heldCount > 0 ? String(localized: "묶음에 넣은 사진 \(String(describing: heldCount))장은 그 날에 둡니다 · 일정으로 되돌린 뒤 옮기세요") : nil
        guard !changes.isEmpty else {
            var result = EditResult(status: nil, undoToken: nil); result.notice = note; return result
        }
        let uncertain = changes.values.filter { $0 != nil }.count
        var text = String(localized: "\(String(describing: changes.count))장을 \(String(describing: day.number))일차로 옮겼습니다")
        if uncertain > 0 { text += String(localized: " · 촬영 시각과 다른 날이라 시각을 불확실로 둡니다") }
        var result = try await writeDayPlacements(changes, tripID: input.tripID, name: String(localized: "다른 날로 옮기기"), note: note)
        result = EditResult(status: text, undoToken: result.undoToken).with(notice: note)
        return result
    }

    /// 원래 날로 되돌리기: photos the owner put in another day go back to the day they were taken on; a photo taken outside every day of the trip stays.
    func returnToCaptureDay(_ input: PhotoReturnToDayParams) async throws -> EditResult {
        let trip = try await loadTrip(input.tripID, reloading: false)
        guard !trip.workspace.isHistorical else { throw ServiceError(kind: "readOnly", message: String(localized: "지난 여행 기록은 바꿀 수 없습니다.")) }
        let placed = Set(input.photoIDs.filter { trip.dayPlacements[$0] != nil })
        var changes: [UUID: String?] = [:]
        for photo in trip.workspace.photos where placed.contains(photo.id) {
            guard let time = photo.time, TripRecallDay.index(containing: time, in: trip.days) != nil else { continue }
            changes[photo.id] = .some(nil)
        }
        guard !changes.isEmpty else { return EditResult(status: nil, undoToken: nil) }
        let result = try await writeDayPlacements(changes, tripID: input.tripID, name: String(localized: "원래 날로 되돌리기"), note: nil)
        return EditResult(status: String(localized: "\(String(describing: changes.count))장을 원래 날로 되돌렸습니다."), undoToken: result.undoToken)
    }
}

private extension EditResult {
    func with(notice: String?) -> EditResult { var copy = self; copy.notice = notice; return copy }
}
