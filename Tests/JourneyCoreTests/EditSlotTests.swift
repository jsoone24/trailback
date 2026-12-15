import Foundation
import Testing
@testable import JourneyCore

/// Where and when a photo moved in place stands, and the place edits that undo. Synthetic values only.
struct EditSlotTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private func at(_ minutes: Double) -> Date { Self.start.addingTimeInterval(minutes * 60) }
    private func point(_ minutes: Double, _ latitude: Double, _ longitude: Double) throws -> EditSlot.Point {
        // Away from 0°N 0°E, which the app reads as no position.
        EditSlot.Point(time: at(minutes), coordinate: try GeoCoordinate(latitude: 10 + latitude, longitude: 20 + longitude))
    }

    @Test func photosPlacedInAGapShareItEvenlyAndKeepTheirOrder() {
        #expect(EditSlot.slotTimes(before: at(0), after: at(30), count: 2) == [at(10), at(20)])
        #expect(EditSlot.slotTimes(before: at(0), after: at(10), count: 1) == [at(5)])
        // The end of a day: a minute after the last photo each.
        #expect(EditSlot.slotTimes(before: at(0), after: nil, count: 3) == [at(1), at(2), at(3)])
        // The start of a day: a minute apart, ending a minute before the first photo.
        #expect(EditSlot.slotTimes(before: nil, after: at(10), count: 2) == [at(8), at(9)])
        // A gap too small to share keeps a second between neighbours.
        let tight = EditSlot.slotTimes(before: at(0), after: at(0).addingTimeInterval(2), count: 4)
        #expect(tight == (1...4).map { at(0).addingTimeInterval(Double($0)) })
        #expect(zip(tight, tight.dropFirst()).allSatisfy { $0 < $1 })
        #expect(EditSlot.slotTimes(before: nil, after: nil, count: 2).isEmpty)
        #expect(EditSlot.slotTimes(before: at(0), after: at(10), count: 0).isEmpty)
    }

    @Test func aPlaceAtATimeComesFromTheRouteThenTheNeighboursThenTheNearestPhoto() throws {
        let route = [try point(0, 0, 0), try point(10, 0, 0.01)]
        let photos = [try point(-60, 1, 1), try point(60, 1, 2)]
        // On the route at that moment, halfway along its leg.
        let onRoute = try #require(EditSlot.slotCoordinate(at: at(5), route: route, photos: photos))
        #expect(abs(onRoute.latitude - 10) < 1e-6 && abs(onRoute.longitude - 20.005) < 1e-6)
        // Off the route's time, between the photos either side by time, along the great circle.
        let between = try #require(EditSlot.slotCoordinate(at: at(30), route: route, photos: photos))
        #expect(abs(between.longitude - 21.75) < 0.01 && abs(between.latitude - 11) < 0.02)
        // Before every photo, the nearest one in time.
        #expect(EditSlot.slotCoordinate(at: at(-120), route: route, photos: photos) == photos[0].coordinate)
        // Readings too far apart in time say nothing about the time between them.
        let sparse = [try point(0, 0, 0), try point(120, 0, 0.01)]
        let fallback = try #require(EditSlot.slotCoordinate(at: at(30), route: sparse, photos: photos))
        #expect(abs(fallback.latitude - 11) < 0.02)
        #expect(EditSlot.slotCoordinate(at: at(0), route: [], photos: []) == nil)
    }

    @Test func theTimeTheRoutePassedAPlaceIsTheInverse() throws {
        let route = [try point(0, 0, 0), try point(10, 0, 0.01), try point(20, 0.01, 0.01)]
        // A point beside the first leg, three tenths of the way along it.
        let time = try #require(EditSlot.routeTime(near: try GeoCoordinate(latitude: 10.0005, longitude: 20.003), route: route))
        #expect(abs(time.timeIntervalSince(at(3))) < 2)
        // Round trip with slotCoordinate.
        let there = try #require(EditSlot.slotCoordinate(at: at(15), route: route, photos: []))
        let back = try #require(EditSlot.routeTime(near: there, route: route))
        #expect(abs(back.timeIntervalSince(at(15))) < 2)
        // Far from every leg, no time.
        #expect(EditSlot.routeTime(near: try GeoCoordinate(latitude: 11, longitude: 21), route: route) == nil)
        // Of an out-and-back road, the earlier pass.
        let outAndBack = [try point(0, 0, 0), try point(10, 0, 0.01), try point(20, 0, 0)]
        let earlier = try #require(EditSlot.routeTime(near: try GeoCoordinate(latitude: 10, longitude: 20.005), route: outAndBack))
        #expect(abs(earlier.timeIntervalSince(at(5))) < 2)
    }

    @Test func aShiftKeepsWhatKindOfTimeItIs() {
        let camera = ClockParameters.shifted(ClockParameters(timeZoneID: "Asia/Seoul", offsetSeconds: 60), by: 3600)
        #expect(camera.timeZoneID == "Asia/Seoul" && camera.offsetSeconds == 3660 && camera.reportedCaptureTime == nil)
        #expect(ClockParameters.shifted(nil, by: -120).offsetSeconds == -120)
        let typed = ClockParameters.shifted(ClockParameters(timeZoneID: "UTC", reportedCaptureTime: at(0)), by: 600)
        #expect(typed.reportedCaptureTime == at(10) && typed.offsetSeconds == 0)
        let estimate = ClockParameters.shifted(ClockParameters(estimatedCaptureTime: at(0)), by: 600)
        #expect(estimate.estimatedCaptureTime == at(10) && estimate.isEstimate)
        let zoned = ClockParameters.zoned(ClockParameters(offsetSeconds: 30, driftPPM: 5, anchor: at(0)), "Europe/Paris")
        #expect(zoned.timeZoneID == "Europe/Paris" && zoned.offsetSeconds == 30 && zoned.driftPPM == 5 && zoned.anchor == at(0))
    }

    @Test func placesSetTogetherComeBackWithWhatTheyReplaced() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let originals = [try helper.photo(fixture, "A.jpg"), try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: nil)]
        let hashes = try originals.map { try FileDigest.sha256(of: $0) }
        let library = try LibrarySession.create(at: fixture.library, title: "Place undo")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos.sorted { $0.filename < $1.filename }
        try #require(photos.count == 2)
        let named = try await library.setPhotoPlaceAnchor(photoID: photos[0].id, expectedRevisionID: nil, placeName: "Synthetic square",
            coordinate: try GeoCoordinate(latitude: 0, longitude: 0.001), radiusMeters: nil, reason: "Synthetic owner place")
        let pin = try GeoCoordinate(latitude: 0.002, longitude: 0.002)
        let estimate = try ManualPhotoAnchor(placeName: "", coordinate: pin, radiusMeters: nil, reason: "Synthetic estimate",
            originalSHA256: nil, estimated: true)
        let previous = try await library.setPhotoPlaces([photos[0].id: PhotoPlaceSetting(anchor: estimate), photos[1].id: PhotoPlaceSetting(anchor: estimate)],
            reason: "위치 옮기기")
        #expect(previous[photos[0].id]?.anchor == named.manualAnchor && previous[photos[1].id] == .recorded)
        var temporal = try await LibrarySession.open(at: fixture.library).snapshot().temporal
        #expect(temporal.locationRevision(for: photos[1].id)?.manualAnchor?.isEstimate == true)
        #expect(temporal.locationRevision(for: photos[0].id)?.supersedesID == named.id)
        // Setting back what was there undoes it, against the records as they are now.
        let redo = try await library.setPhotoPlaces(previous, reason: "위치 옮기기 취소")
        temporal = try await library.snapshot().temporal
        #expect(temporal.locationRevision(for: photos[0].id)?.manualAnchor == named.manualAnchor)
        #expect(temporal.locationRevision(for: photos[1].id)?.manualAnchor == nil)
        #expect(temporal.mapPosition(for: photos[1]).basis == .unknown)
        #expect(redo[photos[1].id]?.anchor?.isEstimate == true)
        // A missing photo saves nothing.
        await #expect(throws: (any Error).self) {
            try await library.setPhotoPlaces([photos[0].id: .recorded, UUID(): .recorded], reason: "Synthetic")
        }
        #expect(try await library.snapshot().temporal.locationRevision(for: photos[0].id)?.manualAnchor == named.manualAnchor)
        // Older records without the estimate mark read as the owner's own.
        #expect(named.manualAnchor?.isEstimate == false)
        #expect(temporal.points.isEmpty)
        #expect(try originals.map { try FileDigest.sha256(of: $0) } == hashes)
    }
}
