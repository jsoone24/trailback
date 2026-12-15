import AppKit
import JourneyCore

/// Moving between the itinerary and the map: the day a photo the map asked for belongs to.
extension ArchiveStore {
    /// The day of `days` the itinerary shows the open trip's photo `id` in: the day the owner put it in,
    /// or else the day it was taken on, by its trip time (corrected clock included). One pass over the
    /// trip's photos per request from the map, never per row.
    func recallDay(ofPhoto id: UUID, in workspace: TripWorkspace, days: [TripRecallDay]) -> TripRecallDay? {
        if let placed = itineraryDayPlacements[id], let day = days.first(where: { $0.id == placed }) { return day }
        guard let time = workspace.photos.first(where: { $0.id == id })?.time,
              let index = TripRecallDay.index(containing: time, in: days) else { return nil }
        return days[index]
    }
}

/// 여행 > 선택한 사진: what its items act on. A photo ⌘-picked with others in the itinerary takes the
/// other picked photos along, as its 사진 옵션 menu does; any other photo acts alone.
enum RecallPhotoMenuTarget {
    static func acting(selected: UUID, picked: Set<UUID>) -> Set<UUID> {
        picked.contains(selected) ? picked : [selected]
    }
    /// "사진 3장 " in front of an item that acts on every picked photo; nothing for one photo.
    static func prefix(_ count: Int) -> String { count > 1 ? String(localized: "사진 \(String(describing: count))장 ") : "" }
}

extension ArchiveStore {
    /// The open trip a menu item may change: shown on the trip screen, its newest revision.
    private var editableTripWorkspace: TripWorkspace? {
        guard navigation == "trips", let workspace = tripWorkspace, !workspace.isHistorical,
              workspace.revision.trip.id == selectedTripID else { return nil }
        return workspace
    }
    /// The photos 여행 > 선택한 사진 acts on: the selected one, with the photos ⌘-picked beside it in the
    /// open trip's itinerary. Empty without a selected photo. While a new block's photos are chosen the
    /// picks are not marked, so the selected photo acts alone.
    var menuPhotoIDs: Set<UUID> {
        guard let id = selectedPhotoID else { return [] }
        let picked = editableTripWorkspace != nil && itinerary.tripID == selectedTripID && !itinerary.newRun.isActive ? itinerary.picked : []
        return RecallPhotoMenuTarget.acting(selected: id, picked: picked)
    }
    /// 여행에서 빼기 from the menu bar is offered for a photo of the open trip.
    var canRemoveMenuPhotos: Bool {
        guard let id = selectedPhotoID, editableTripWorkspace != nil else { return false }
        return tripPhotoIDs.contains(id)
    }
    /// Takes the selected photo, and those picked with it, out of the open trip, as 사진 옵션 does: one
    /// photo's capture day is worked out again; picked photos can be of several days.
    func removeMenuPhotosFromTrip() {
        guard canRemoveMenuPhotos, let workspace = editableTripWorkspace else { return }
        let acting = menuPhotoIDs
        var day: TripRecallDay?
        if acting.count == 1, let time = workspace.photos.first(where: { acting.contains($0.id) })?.time {
            day = (try? recallDays(for: workspace))?.first { $0.contains(time) }
        }
        removeFromTrip(acting, day: day, undoManager: NSApp?.mainWindow?.undoManager)
    }
}
