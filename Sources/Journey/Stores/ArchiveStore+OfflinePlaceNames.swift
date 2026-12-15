import Foundation
import JourneyCore

/// The names the place store gave the library's photo spots and stays at 다시 계산 (`nameOfflinePlaces`).
/// Read from the library only, so viewing never needs the store.
extension ArchiveStore {
    func loadOfflinePlaceNames() {
        guard let session else { areaNames.offline = [:]; return }
        Task { [weak self] in
            let names = (try? await session.offlinePlaceNames()) ?? [:]
            guard let self, self.session === session else { return }
            if self.areaNames.offline != names { self.areaNames.offline = names }
            self.localizeOfflinePlaceNames(session)
        }
    }

    /// Names kept before every language was recorded, or from an older build of the place store, take the
    /// store's names now, landmarks included, once per open library and while nothing else waits, when the
    /// store can be read; otherwise they stay as kept until the store is there.
    private func localizeOfflinePlaceNames(_ session: LibrarySession) {
        guard !placeNamesLocalized.contains(session.url), !placeNamesLocalizing else { return }
        placeNamesLocalizing = true
        Task { [weak self] in
            defer { self?.placeNamesLocalizing = false }
            guard await self?.ownerWork.idle(of: [.tripOpening, .libraryTask, .routeMatching], background: true) == true,
                  let places = await Self.keptPlaces(await Self.placeAccess()) else { return }
            self?.placeNamesLocalized.insert(session.url)
            var added = 0, landmarks = 0
            for trip in (try? await session.tripsWithUnlocalizedPlaceNames(buildID: places.namesID)) ?? [] {
                added += (try? await session.localizeOfflinePlaceNames(tripID: trip, places: places)) ?? 0
                landmarks += (try? await session.renameLandmarks(tripID: trip, places: places)) ?? 0
            }
            guard added + landmarks > 0, let self, self.session === session else { return }
            if added > 0 { self.loadOfflinePlaceNames() }
            if landmarks > 0, let trip = self.tripWorkspace?.revision.trip.id,
               let latest = (try? await session.recallLandmarkVisits(tripID: trip)) ?? nil, self.tripWorkspace?.revision.trip.id == trip {
                self.recallLandmarkVisits = latest
            }
        }
    }

    /// The city or town a day is named by in its header: the one holding at least 60% of the day's
    /// located photo time (`OfflinePlaceNameSet.dayName`); nil otherwise or before any spot is named.
    /// The town reads in the app's language (`RecallAreaNames.dayTown`).
    func dayPlace(_ photos: [TripPhotoMoment]) -> String? {
        guard !areaNames.offline.isEmpty else { return nil }
        return areaNames.dayTown(photos.compactMap { photo in
            guard let time = photo.time, let coordinate = shownCoordinate(of: photo) else { return nil }
            return (time, coordinate)
        })
    }
}
