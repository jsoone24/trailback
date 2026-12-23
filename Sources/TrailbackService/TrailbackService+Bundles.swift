import Foundation
import JourneyCore

/// 한 곳으로 모으기 / 나눠 보기 / 앱 판단으로 되돌리기 for a map bundle (`RecallTripMapView.placeBundle`, `expansionCapsule`).
struct BundleShapeParams: Decodable {
    let tripID: UUID; let day: String
    /// `MapPhotoGroup.bundleID`.
    let bundleID: String
    /// `gather` (한 곳으로 모으기), `spread` (나눠 보기) or `app` (앱 판단으로 되돌리기).
    let choice: String
    let expectedRevisionID: UUID?
}

extension OpenTrip {
    /// The bundle's measured photos as the map classifies them (`RecallTripMapView.measuredPoints`): where each was recorded,
    /// with its stated error; an estimated photo has no say.
    func measuredPoints(of bundle: RecallItineraryBundles.Bundle) -> [RecallPhotoBundleShape.Point] {
        let accuracy = photoLookup.accuracies {
            var found: [UUID: Double] = [:]
            for observation in workspace.observations {
                guard let id = observation.recallPhotoID, found[id] == nil, let meters = observation.accuracyMeters else { continue }
                found[id] = meters
            }
            return found
        }
        let byID = photoLookup.photos { Dictionary(workspace.photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
        return bundle.photoIDs.compactMap { id -> RecallPhotoBundleShape.Point? in
            guard !estimatedByApp.contains(id), let photo = byID[id], let time = photo.time,
                  let coordinate = photo.coordinate, !coordinate.isNullIsland, let shown = shownCoordinate(of: photo), !shown.isNullIsland else { return nil }
            return RecallPhotoBundleShape.Point(id: id, time: time, coordinate: coordinate, accuracyMeters: accuracy[id])
        }
    }

    /// What the capsule offers for a bundle: "spread" when the map shows it as one place, "gather" otherwise (nil when no photo can
    /// stand for it), and whether the owner's choice can be taken back.
    func bundleChange(_ bundle: RecallItineraryBundles.Bundle) -> (change: String?, canReset: Bool) {
        guard !workspace.isHistorical else { return (nil, false) }
        let points = measuredPoints(of: bundle)
        let shape = bundle.shape ?? RecallPhotoBundleShape.shape(points)
        let change: String? = shape == .collapsed ? "spread" : (RecallPhotoBundleShape.centre(points) == nil ? nil : "gather")
        return (change, bundle.placement != nil)
    }
}

extension TrailbackService {
    /// A day's bundles as its itinerary lays them out now (`RecallDayTimelineView.mapBundles`).
    func itineraryBundles(trip: OpenTrip, tripID: UUID, day: TripRecallDay) async throws -> RecallItineraryBundles {
        let journals = try await openSession().journalSnapshot()
        let cells = journals.days.first { $0.tripID == tripID && $0.day == day.id }.flatMap { journals.revision(for: $0.id)?.cells } ?? []
        let runs = RecallDayRuns.make(events: trip.events(day: day).items, times: trip.runTimes(day: day), cells: cells)
        return RecallItineraryBundles(tripRevisionID: trip.workspace.revision.id, day: runs.day, runs: runs.runs, cells: cells)
    }

    func setBundleShape(_ input: BundleShapeParams) async throws -> JournalEditResult {
        let trip = try await loadTrip(input.tripID, reloading: false)
        guard !trip.workspace.isHistorical else {
            throw ServiceError(kind: "readOnly", message: String(localized: "지난 분석의 여행에는 기록을 쓸 수 없습니다."))
        }
        let day = try self.day(input.day, of: trip)
        let bundles = try await itineraryBundles(trip: trip, tripID: input.tripID, day: day)
        guard let bundle = bundles.bundles.first(where: { $0.id == input.bundleID }), let member = bundle.photoIDs.first else {
            throw ServiceError.notFound("Bundle \(input.bundleID)")
        }
        let placement: JournalCell.MapPlacement?
        let name: String
        switch input.choice {
        case "spread": placement = .spread; name = String(localized: "나눠 보기")
        case "gather":
            // All at the measured photo nearest the whole bundle's middle: a real position, never a made-up one.
            guard let centre = RecallPhotoBundleShape.centre(trip.measuredPoints(of: bundle)) else {
                throw ServiceError(kind: "failed", message: String(localized: "이 묶음에는 위치가 기록된 사진이 없어 한 곳으로 모을 수 없습니다."))
            }
            placement = .at(photoID: centre.id); name = String(localized: "한 곳으로 모으기")
        case "app": placement = nil; name = String(localized: "앱 판단으로 되돌리기")
        default: throw ServiceError.invalidParams("choice must be gather, spread or app")
        }
        let photoDay = bundles.photoDay
        let result = try await editJournal(tripID: input.tripID, dayID: input.day, expected: input.expectedRevisionID, cellID: bundle.cellID, name: name) { notebook, _ in
            try notebook.setMapPlacement(placement, forRunHolding: member, in: photoDay)
        }
        mapCameras = mapCameras.filter { !$0.key.hasPrefix("\(input.tripID):") }
        await scheduleEditRecalculation(retimed: [], replaced: Set(bundle.photoIDs), previousTimes: [])
        return result
    }
}
