import Foundation
import Testing
@testable import JourneyCore

struct RecallPhotoEpisodeTests {
    func moment(_ seconds: Double, _ longitude: Double?) throws -> TripPhotoMoment {
        TripPhotoMoment(photoID: UUID(), time: TripTests.start.addingTimeInterval(seconds),
            coordinate: try longitude.map { try GeoCoordinate(latitude: 0, longitude: $0) },
            locationBasis: longitude == nil ? .unknown : .embedded, clockRevisionID: nil, locationRevisionID: nil)
    }
    @Test func ninetyMinuteBoundaryStartsAnotherEpisode() throws {
        let before = try RecallPhotoEpisodes.groups([moment(0,0),moment(5399,0)], timeZoneID: "UTC")
        let exact = try RecallPhotoEpisodes.groups([moment(0,0),moment(5400,0)], timeZoneID: "UTC")
        #expect(before.count == 1 && exact.count == 2)
    }
    @Test func missingFirstNamedCoordinateDoesNotJoinDistantKnownPlaces() throws {
        func named(_ seconds: Double, _ longitude: Double?) throws -> TripPhotoMoment {
            let point = try longitude.map { try GeoCoordinate(latitude: 0, longitude: $0) }
            let anchor = try ManualPhotoAnchor(placeName: "카페", coordinate: point, radiusMeters: nil,
                reason: "Generated human name", originalSHA256: nil)
            return TripPhotoMoment(photoID: UUID(), time: TripTests.start.addingTimeInterval(seconds), coordinate: point,
                locationBasis: .humanAnchor, clockRevisionID: nil, locationRevisionID: nil, manualAnchor: anchor)
        }
        let photos = try [named(0,nil),named(60,0),named(120,0.02)]
        let groups = try RecallPhotoEpisodes.groups(photos,timeZoneID: "UTC")
        #expect(groups.map { $0.photos.count } == [2,1])
        #expect(groups.flatMap(\.photos) == photos)
    }
    @Test func humanPlaceNamesStayHumanAssociationsWithoutInventedCoordinates() throws {
        let anchor = try ManualPhotoAnchor(placeName: "가상 공항", coordinate: nil, radiusMeters: nil,
            reason: "Generated human association", originalSHA256: nil)
        func photo(_ seconds: Double, _ anchor: ManualPhotoAnchor?) -> TripPhotoMoment {
            TripPhotoMoment(photoID: UUID(), time: TripTests.start.addingTimeInterval(seconds), coordinate: nil,
                locationBasis: anchor == nil ? .unknown : .humanAnchor, clockRevisionID: nil, locationRevisionID: nil, manualAnchor: anchor)
        }
        let photos = [photo(0,anchor),photo(1200,anchor),photo(1300,nil),photo(1400,anchor)]
        let groups = try RecallPhotoEpisodes.groups(photos, timeZoneID: "UTC")
        #expect(groups.map { $0.photos.count } == [2,1,1])
        #expect(groups[0].kind == .humanPlace && groups[0].placeName == "가상 공항")
        #expect(groups.flatMap(\.photos).allSatisfy { $0.coordinate == nil })
    }
    @Test func nearbyPicturesStayTogetherBeyondFiveMinutesAndReturningPlaceIsSeparate() throws {
        let a = try moment(0, 0), b = try moment(1200, 0.0003)
        let distant = try moment(1300, 0.02), returned = try moment(1400, 0)
        let groups = try RecallPhotoEpisodes.groups([returned,b,distant,a], timeZoneID: "UTC")
        #expect(groups.map { $0.photos.count } == [2,1,1])
        #expect(groups.flatMap(\.photos).map(\.id) == [a,b,distant,returned].map(\.id))
        #expect(groups[0].kind == .nearbyPhotos)
        #expect(groups.map(\.id) == [a,distant,returned].map(\.id))
    }
    @Test func unlocatedPicturesDoNotAcquireNearbyPhotoGPSAndGapsStartNewEpisodes() throws {
        let photos = try [moment(0, 0), moment(60, nil), moment(120, 0), moment(6000, 0)]
        let groups = try RecallPhotoEpisodes.groups(photos, timeZoneID: "UTC")
        #expect(groups.count == 4 && groups[1].kind == .unlocated)
        #expect(groups[1].photos.first?.coordinate == nil)
        #expect(groups.flatMap(\.photos).map(\.id) == photos.map(\.id))
        #expect(throws: (any Error).self) { try RecallPhotoEpisodes.groups([photos[0],photos[0]], timeZoneID: "UTC") }
    }
    @Test func displayCalendarDaySeparatesSamePlaceWithoutMakingUpMissingTimes() throws {
        let a = try moment(23*3600+55*60, 0), b = try moment(24*3600+5*60, 0)
        let unknown = TripPhotoMoment(photoID: UUID(), time: nil, coordinate: nil, locationBasis: .unknown,
            clockRevisionID: nil, locationRevisionID: nil)
        let utc = try RecallPhotoEpisodes.groups([a,b,unknown], timeZoneID: "UTC")
        #expect(utc.count == 3 && utc.last?.photos.first?.time == nil)
        let seoul = try RecallPhotoEpisodes.groups([a,b], timeZoneID: "Asia/Seoul")
        #expect(seoul.count == 1)
    }
    @Test func unlocatedDayOfPausesSplitsAtEachStopWhileABurstStaysTogether() throws {
        // 200 photos with no GPS: 20 stops of 10 shots 30 s apart, a 40-minute pause between stops.
        let day = try (0..<200).map { try moment(Double($0 / 10) * 40 * 60 + Double($0 % 10) * 30, nil) }
        let groups = try RecallPhotoEpisodes.groups(day, timeZoneID: "UTC")
        #expect(groups.count == 20 && groups.allSatisfy { $0.photos.count == 10 && $0.kind == .unlocated && $0.placeName == nil })
        #expect(groups.flatMap(\.photos).map(\.id) == day.map(\.id))
        let burst = try (0..<50).map { try moment(Double($0) * 20, nil) }
        #expect(try RecallPhotoEpisodes.groups(burst, timeZoneID: "UTC").count == 1)
        let boundary = try [moment(0, nil), moment(1499, nil), moment(1499 + 1500, nil)]
        #expect(try RecallPhotoEpisodes.groups(boundary, timeZoneID: "UTC").map { $0.photos.count } == [2, 1])
        let located = try [moment(0, 0), moment(3000, 0)]
        #expect(try RecallPhotoEpisodes.groups(located, timeZoneID: "UTC").count == 1)
    }
    /// A photo with no recorded position, put at `longitude` from the photos before and after it.
    func placedMoment(_ seconds: Double, _ longitude: Double) throws -> TripPhotoMoment {
        TripPhotoMoment(photoID: UUID(), time: TripTests.start.addingTimeInterval(seconds),
            coordinate: try GeoCoordinate(latitude: 0, longitude: longitude), locationBasis: .unknown, clockRevisionID: nil, locationRevisionID: nil)
    }
    @Test func photosPlacedFromTheirNeighboursJoinTheirGroupInsteadOfSplittingIt() throws {
        // Two cameras at one spot: recorded and placed photos alternate within the same minute.
        let photos = try [moment(0, 0), placedMoment(10, 0.0001), moment(20, 0.0002), placedMoment(30, 0.0002), moment(40, 0.0001),
                          placedMoment(600, 0.0003)]
        let placed = Set(photos.filter { $0.locationBasis == .unknown }.map(\.id))
        let groups = try RecallPhotoEpisodes.groups(photos, timeZoneID: "UTC", placed: placed)
        #expect(groups.count == 1 && groups[0].photos.map(\.id) == photos.map(\.id))
        // Placed far away, it is somewhere else.
        let away = try [moment(0, 0), placedMoment(10, 0.02), moment(20, 0)]
        #expect(try RecallPhotoEpisodes.groups(away, timeZoneID: "UTC", placed: [away[1].id]).count == 3)
    }
    @Test func placedPhotosStayInsideALandmarkVisitTheirNeighboursAreIn() throws {
        let recorded = try [moment(3600, 0), moment(3660, 0.0001), moment(3900, 0.0002)]
        let between = try [placedMoment(3630, 0.0001), placedMoment(3720, 0.0001), placedMoment(3800, 0.0002)]
        let ahead = try placedMoment(3580, 0)
        let visit = RecallPhotoEpisodeContext(id: UUID(), sourceID: UUID(), reviewID: nil, basis: .landmarkVisit, title: "시험 기념탑",
            start: recorded[0].time!, end: recorded[2].time!, coordinate: try GeoCoordinate(latitude: 0, longitude: 0.0001), radiusMeters: 300,
            mode: .unknown, sourcePath: "test", memberPhotoIDs: Set(recorded.map(\.id)))
        let photos = [ahead] + recorded + between
        let placed = Set(([ahead] + between).map(\.id))
        let groups = try RecallPhotoEpisodes.groups(photos, timeZoneID: "UTC", contexts: [visit], placed: placed)
        #expect(groups.count == 1 && groups[0].context?.id == visit.id && groups[0].photos.count == 7)
        // Without knowing they were placed, the visit is cut at each of them, as before.
        #expect(try RecallPhotoEpisodes.groups(photos, timeZoneID: "UTC", contexts: [visit]).count > 1)
    }
    @Test func aPlacedPhotoKeepsTheTimeOnlyVisitItWasTakenIn() throws {
        // A visit known by its time and place; the photo's placed position lies outside its radius.
        let recorded = try [moment(3600, 0), moment(3700, 0)]
        let placedOff = try placedMoment(3650, 0.01)
        let visit = RecallPhotoEpisodeContext(id: UUID(), sourceID: UUID(), reviewID: nil, basis: .timelineVisit, title: "시험 카페",
            start: recorded[0].time!, end: recorded[1].time!.addingTimeInterval(60), coordinate: try GeoCoordinate(latitude: 0, longitude: 0),
            radiusMeters: 250, mode: .unknown, sourcePath: "test")
        let photos = [recorded[0], placedOff, recorded[1]]
        let groups = try RecallPhotoEpisodes.groups(photos, timeZoneID: "UTC", contexts: [visit], placed: [placedOff.id])
        #expect(groups.count == 1 && groups[0].context?.id == visit.id)
    }
    @Test func placedPhotosOnTheWayToALandmarkStayOutOfItsVisit() throws {
        // Photos placed along a walk about 1 km before the landmark, then the visit's recorded photos.
        let walk = try [placedMoment(3000, -0.009), placedMoment(3300, -0.008)]
        let recorded = try [moment(3600, 0), moment(3700, 0.0001)]
        let visit = RecallPhotoEpisodeContext(id: UUID(), sourceID: UUID(), reviewID: nil, basis: .landmarkVisit, title: "시험 기념탑",
            start: recorded[0].time!, end: recorded[1].time!, coordinate: try GeoCoordinate(latitude: 0, longitude: 0), radiusMeters: 300,
            mode: .unknown, sourcePath: "test", memberPhotoIDs: Set(recorded.map(\.id)))
        let groups = try RecallPhotoEpisodes.groups(walk + recorded, timeZoneID: "UTC", contexts: [visit], placed: Set(walk.map(\.id)))
        #expect(groups.count == 2)
        #expect(groups.last?.context?.id == visit.id && groups.last?.photos.map(\.id) == recorded.map(\.id))
    }
    @Test func aPlacedPhotoAfterAMoveDoesNotJoinItByStandingNearItsStart() throws {
        let recorded = try [moment(0, 0), moment(300, 0.01)]
        let move = RecallPhotoEpisodeContext(id: UUID(), sourceID: UUID(), reviewID: nil, basis: .timelineMovement, title: "시험 이동",
            start: recorded[0].time!, end: recorded[0].time!.addingTimeInterval(600), coordinate: nil, radiusMeters: 250,
            mode: .unknown, sourcePath: "test")
        let after = try placedMoment(700, 0.0001)
        let groups = try RecallPhotoEpisodes.groups(recorded + [after], timeZoneID: "UTC", contexts: [move], placed: [after.id])
        #expect(groups.count == 2 && groups[0].context?.id == move.id && groups[0].photos.count == 2)
    }
    @Test func aGroupOfOnlyPlacedPhotosIsUnlocated() throws {
        // Placed mid-way between readings far apart, with no recorded photo near them.
        let photos = try [moment(0, 0), placedMoment(600, 0.012), placedMoment(660, 0.0121), moment(1200, 0.024)]
        let groups = try RecallPhotoEpisodes.groups(photos, timeZoneID: "UTC", placed: [photos[1].id, photos[2].id])
        #expect(groups.map(\.kind) == [.nearbyPhotos, .unlocated, .nearbyPhotos])
        // A recorded photo joined to them makes the group a located one.
        let joined = try [placedMoment(0, 0), moment(60, 0.0001)]
        #expect(try RecallPhotoEpisodes.groups(joined, timeZoneID: "UTC", placed: [joined[0].id]).map(\.kind) == [.nearbyPhotos])
    }
}
