import AppKit
import Foundation
import JourneyCore

/// Chapters ("구간") of the open trip: named runs of days the owner makes in the day column, or the
/// app proposes from where the photos were taken. Every edit replaces the trip's whole set, so ⌘Z
/// puts the previous set back.
extension ArchiveStore {
    /// Reads the trip's chapters when the trip opens or changes.
    func loadTripChapters(tripID: UUID) async {
        guard let session else { tripChapters = []; return }
        do {
            let chapters = try await session.tripChapters(tripID: tripID)
            guard tripWorkspace?.revision.trip.id == tripID else { return }
            tripChapters = chapters
        } catch {
            guard tripWorkspace?.revision.trip.id == tripID else { return }
            tripChapters = []
            reportOnStatusLine("여행 구간을 읽지 못했습니다", error)
        }
    }

    /// Shows `chapters` at once and saves them; undo returns the set shown before.
    func replaceTripChapters(_ chapters: [TripChapter], tripID: UUID, actionName: String, undoManager: UndoManager?) {
        guard let session, tripWorkspace?.revision.trip.id == tripID else { return }
        let previous = tripChapters.filter { $0.tripID == tripID }
        guard previous != chapters else { return }
        if let undo = undoManager ?? NSApp.keyWindow?.undoManager {
            undo.registerUndo(withTarget: self) { store in
                store.replaceTripChapters(previous, tripID: tripID, actionName: actionName, undoManager: undo)
            }
            undo.setActionName(actionName)
        }
        tripChapters = chapters
        Task { [weak self] in
            do { try await session.replaceTripChapters(tripID: tripID, with: chapters) }
            catch {
                self?.reportOnStatusLine("구간을 저장하지 못했습니다", error)
                await self?.loadTripChapters(tripID: tripID)
            }
        }
    }

    /// Proposes chapters from the time zone at each located photo (no regional data, nothing sent
    /// anywhere) and names them by an area name already kept on this Mac when that name covers a
    /// clear share of the chapter's photos; otherwise a chapter shows its days. The time zone is
    /// only a key for where the region changes, never a title. The owner's chapters stay; earlier
    /// proposals are replaced.
    func suggestTripChapters(days: [TripRecallDay], undoManager: UndoManager?) {
        guard let workspace = tripWorkspace, !days.isEmpty else { return }
        let tripID = workspace.revision.trip.id
        // Photos of the 임시 보관함 stand nowhere for now, as on the maps.
        let hidden = hiddenOffRoutePhotoIDs.union(trayPhotoIDs)
        let starts = days.map(\.interval.start)
        // Located photos by day number, with the area name already known for the spot.
        var located: [(day: Int, coordinate: GeoCoordinate, name: String?)] = []
        located.reserveCapacity(workspace.photos.count)
        for moment in workspace.photos where moment.locationBasis != .unknown && !hidden.contains(moment.id) {
            guard let time = moment.time, let coordinate = moment.coordinate ?? photoEstimates[moment.id], !coordinate.isNullIsland else { continue }
            // The last day starting at or before the photo, found by halving.
            var low = 0, high = starts.count
            while low < high { let mid = (low + high) / 2; if starts[mid] <= time { low = mid + 1 } else { high = mid } }
            guard low > 0, days[low - 1].contains(time) else { continue }
            located.append((days[low - 1].number, coordinate, areaNames.name(at: coordinate)))
        }
        let dayZones = Dictionary(days.compactMap { day in day.localTimeZoneID.map { (day.number, $0) } }, uniquingKeysWith: { first, _ in first })
        let dayCount = days.count
        status = String(localized: "구간을 제안하는 중…")
        let photos = located
        Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { () -> [TripChapter] in
                let index = try? WorldTimeZoneResource.index.get()
                func lookUp(_ coordinate: GeoCoordinate) -> String? { (try? index?.timeZoneIDs(at: coordinate))?.flatMap { $0.sorted().first } }
                // About 5 km: neighbouring photos share one lookup. Each photo's key stands alone: in runs
                // of photos side by side, joined in order; one run of 1,024 photos or fewer is made here.
                let keyRun = max(1_024, photos.count / (RoutingTuning.workers * 4) + 1)
                let keys = ParallelWork.mapInOrder(Array(stride(from: 0, to: photos.count, by: keyRun))) { start -> [String] in
                    photos[start..<min(start + keyRun, photos.count)].map { String(format: "%.2f,%.2f", $0.coordinate.latitude, $0.coordinate.longitude) }
                }.flatMap { $0 }
                // The first photo at each spot is looked up whatever came before it, and each lookup stands
                // alone: in runs of those photos, all runs at once, joined in order. The photos are then
                // gone through in order as before; a later photo at a spot whose lookup found nothing is
                // looked up there.
                var seen = Set<String>()
                let firsts = keys.indices.filter { seen.insert(keys[$0]).inserted }
                let run = max(32, firsts.count / (RoutingTuning.workers * 4) + 1)
                let found = ParallelWork.mapInOrder(Array(stride(from: 0, to: firsts.count, by: run))) { start -> [String?] in
                    firsts[start..<min(start + run, firsts.count)].map { lookUp(photos[$0].coordinate) }
                }
                var lookedUp = [String??](repeating: nil, count: photos.count)
                for (offset, zone) in zip(firsts, found.joined()) { lookedUp[offset] = .some(zone) }
                var zoneCache: [String: String] = [:]
                var regions: [Int: [String]] = [:], names: [Int: [String]] = [:], counts: [Int: Int] = [:]
                for (offset, photo) in photos.enumerated() {
                    counts[photo.day, default: 0] += 1
                    let key = keys[offset]
                    let zone: String?
                    if let cached = zoneCache[key] { zone = cached }
                    else {
                        let looked: String? = if let early = lookedUp[offset] { early } else { lookUp(photo.coordinate) }
                        zone = looked ?? dayZones[photo.day]
                        if let zone { zoneCache[key] = zone }
                    }
                    if let zone { regions[photo.day, default: []].append(zone) }
                    if let name = photo.name { names[photo.day, default: []].append(name) }
                }
                let samples = counts.keys.sorted().map {
                    TripChapterDaySample(day: $0, regions: regions[$0] ?? [], names: names[$0] ?? [], photoCount: counts[$0])
                }
                return TripChapterSuggester.suggest(tripID: tripID, samples: samples, dayCount: dayCount)
            }
            let suggestions = await worker.value
            guard let self, self.tripWorkspace?.revision.trip.id == tripID else { return }
            let current = self.tripChapters.filter { $0.tripID == tripID }
            let next = TripChapterEdits.applySuggestions(suggestions, to: current, dayCount: dayCount)
            let proposed = next.filter { $0.origin == .suggested }.count
            self.status = proposed == 0 ? String(localized: "새로 제안할 구간이 없습니다. 사진을 찍은 지역이 바뀐 날을 찾지 못했습니다.")
                : String(localized: "구간 \(String(describing: proposed))개를 제안했습니다. 이름이나 색을 바꾸면 확정됩니다.")
            self.replaceTripChapters(next, tripID: tripID, actionName: String(localized: "구간 자동 제안"), undoManager: undoManager)
        }
    }
}
