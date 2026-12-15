import Foundation
import Testing
@testable import JourneyCore

struct RecallAirportChapterTests {
    private let start = Date(timeIntervalSince1970: 1_730_000_000)
    private func airport(_ id: String, longitude: Double) throws -> AirportPlace {
        AirportPlace(id: id, iata: nil, name: id, coordinate: try GeoCoordinate(latitude: 37, longitude: longitude),
                     country: "XX", type: "large_airport", scheduledService: true)
    }
    @Test func timestampTieCannotBecomeAVisitByUUIDOrdering() throws {
        let a = try airport("Airport", longitude: 1)
        let day = TripRecallDay(id: "one", number: 1, interval: DateInterval(start: start, duration: 300))
        let ids = (1...4).map { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", $0))! }
        let sequence = [(0, true), (0, false), (100, false), (100, true)].enumerated().map { i, pair in
            TripPhotoMoment(photoID: ids[i], time: start.addingTimeInterval(Double(pair.0)), coordinate: pair.1 ? a.coordinate : nil,
                locationBasis: pair.1 ? .embedded : .unknown, clockRevisionID: nil, locationRevisionID: nil)
        }
        let index = try RecallAirportChapter.index(photos: sequence, days: [day], catalog: AirportCatalog(data: JSONEncoder().encode([a])))
        #expect(index[ids[0]]?.bracketedPhotoIDs == [])
    }
    @Test func keepsDistinctClockTimesAndDayBoundariesWithoutAdoptingMissingOrConflictingGPS() throws {
        let airport = try airport("Synthetic", longitude: 1)
        let catalog = try AirportCatalog(data: JSONEncoder().encode([airport]))
        func photo(_ t: Double, located: Bool = true) -> TripPhotoMoment {
            .init(photoID: UUID(), time: start.addingTimeInterval(t), coordinate: located ? airport.coordinate : nil,
                  locationBasis: located ? .embedded : .unknown, clockRevisionID: nil, locationRevisionID: nil)
        }
        let photos = [photo(0),photo(0),photo(90),photo(100, located: false),photo(110),photo(190),photo(200),photo(275),photo(355),photo(5500),photo(5501)]
        let days = [0,1].map { i in TripRecallDay(id: String(i), number: i+1,
            interval: DateInterval(start: start.addingTimeInterval(Double(i)*250), duration: i == 0 ? 250 : 10000)) }
        let result = try RecallAirportChapter.index(photos: photos.reversed(), days: days, catalog: catalog, excluding: [photos[6].id])
        #expect(result[photos[0].id]?.captures.count == 5)
        #expect(result[photos[3].id] == nil && result[photos[6].id] == nil)
        #expect(result[photos[4].id]?.id == result[photos[0].id]?.id)
        #expect(result[photos[0].id]?.bracketedPhotoIDs == [photos[3].id])
        #expect(result[photos[0].id]?.borderingCaptures[photos[3].id]?.map(\.id) == [photos[2].id, photos[4].id])
        #expect(result[photos[7].id]?.id != result[photos[4].id]?.id)
        #expect(result[photos[8].id]?.captures.count == 4)
        let short = try RecallAirportChapter.index(photos: [photos[0],photos[1]], days: days, catalog: catalog)
        #expect(short.isEmpty)
    }
    @Test func longGapOrDistantEndpointsCannotLocateAnInterveningPhoto() throws {
        let a = try airport("Single", longitude: 1)
        let catalog = try AirportCatalog(data: JSONEncoder().encode([a]))
        let days = [TripRecallDay(id:"day",number:1,interval:DateInterval(start:start,duration:20000))]
        for (endTime, longitude) in [(3700.0, 1.0), (300.0, 1.02)] {
            let samples = [(0.0, Optional(a.coordinate)), (200.0, nil), (endTime, try GeoCoordinate(latitude:37,longitude:longitude))]
            let moments = samples.map { t, coordinate in TripPhotoMoment(photoID:UUID(),time:start.addingTimeInterval(t),coordinate:coordinate,
                locationBasis:coordinate == nil ? .unknown : .embedded,clockRevisionID:nil,locationRevisionID:nil) }
            let result = try RecallAirportChapter.index(photos:moments,days:days,catalog:catalog)
            #expect(result[moments[0].id]?.bracketedPhotoIDs == [])
            #expect(result[moments[1].id] == nil)
        }
    }
    @Test func competingAirportsAndReviewedCoordinatesDoNotSupplyObservedAirportChapters() throws {
        let a = try airport("First", longitude: 1), b = try airport("Second", longitude: 1.001)
        let photos = [0, 100].map { t in TripPhotoMoment(photoID: UUID(), time: start.addingTimeInterval(Double(t)),
            coordinate: a.coordinate, locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil) }
        let days = [TripRecallDay(id: "one", number: 1, interval: DateInterval(start: start, duration: 10000))]
        #expect(try RecallAirportChapter.index(photos: photos, days: days, catalog: AirportCatalog(data: JSONEncoder().encode([a,b]))).isEmpty)
        let corrected = photos.map { p in TripPhotoMoment(photoID:p.id,time:p.time,coordinate:p.coordinate,
            locationBasis:.reviewedEstimate,clockRevisionID:nil,locationRevisionID:UUID()) }
        #expect(try RecallAirportChapter.index(photos: corrected, days: days, catalog: AirportCatalog(data: JSONEncoder().encode([a]))).isEmpty)
    }
    @Test func locatedPhotosLeftOutOfAChapterStillReadAsTheirAirportAndShareItsPlace() throws {
        let a = try airport("Synthetic", longitude: 1)
        let catalog = try AirportCatalog(data: JSONEncoder().encode([a]))
        let away = try GeoCoordinate(latitude: 37, longitude: 1.5)
        func photo(_ t: Double, at coordinate: GeoCoordinate?) -> TripPhotoMoment {
            .init(photoID: UUID(), time: start.addingTimeInterval(t), coordinate: coordinate,
                  locationBasis: coordinate == nil ? .unknown : .embedded, clockRevisionID: nil, locationRevisionID: nil)
        }
        let chaptered = [photo(0, at: a.coordinate), photo(90, at: a.coordinate)]
        // The same position over and over: left out of the chapter, as a repeated fix is.
        let repeated = [photo(1200, at: a.coordinate), photo(1201, at: a.coordinate), photo(1202, at: a.coordinate)]
        let unlocated = photo(1300, at: nil), elsewhere = photo(9000, at: away)
        let all = chaptered + repeated + [unlocated, elsewhere]
        let days = [TripRecallDay(id: "one", number: 1, interval: DateInterval(start: start, duration: 20_000))]
        let chapters = try RecallAirportChapter.index(photos: all, days: days, catalog: catalog, excluding: Set(repeated.map(\.id)))
        #expect(chapters[chaptered[0].id]?.captures.count == 2)
        #expect(repeated.allSatisfy { chapters[$0.id] == nil } && chapters[unlocated.id] == nil)

        let located = try RecallAirportChapter.locatedAirports(photos: all, catalog: catalog)
        // The repeated photos read as the airport they were taken at, and share the chapter's place.
        let named = try #require(RecallAirportChapter.airport(of: repeated, located: located))
        #expect(named.displayName == a.displayName)
        let chapter = try #require(chapters[chaptered[0].id])
        #expect(RecallAirportChapter.placeID(named) == RecallAirportChapter.placeID(chapter.airport))
        // A photo without a position names nothing and is given none.
        #expect(located[unlocated.id] == nil)
        #expect(RecallAirportChapter.airport(of: repeated + [unlocated], located: located)?.id == a.id)
        // A group away from any airport keeps its own (area) name; one reaching beyond the airport is not named by it.
        #expect(located[elsewhere.id] == nil)
        #expect(RecallAirportChapter.airport(of: [elsewhere], located: located) == nil)
        #expect(RecallAirportChapter.airport(of: repeated + [elsewhere], located: located) == nil)
        #expect(RecallAirportChapter.airport(of: [unlocated], located: located) == nil)
    }
    @Test func onlyAnUnmovedNearbyGroupCloseToAPointOnlyAirportReadsAsIt() throws {
        let a = try airport("Synthetic", longitude: 1)
        let catalog = try AirportCatalog(data: JSONEncoder().encode([a]))
        // About 1 km and 3 km east of the reference point at this latitude.
        func photo(longitude: Double) throws -> TripPhotoMoment {
            .init(photoID: UUID(), time: start, coordinate: try GeoCoordinate(latitude: 37, longitude: longitude),
                  locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
        }
        let near = try photo(longitude: 1.0113), far = try photo(longitude: 1.0338)
        let located = try RecallAirportChapter.locatedAirports(photos: [near, far], catalog: catalog)
        #expect(located[near.id]?.id == a.id)
        // Beyond the reach of an airport known by its point alone: the group keeps its area's name.
        #expect(located[far.id] == nil)
        #expect(RecallAirportChapter.airport(of: [far], located: located) == nil)
        #expect(RecallAirportChapter.airport(of: [near], located: located)?.id == a.id)
        // A photo the app moved (a stale fix placed on the flight path, say) does not name the airport.
        #expect(RecallAirportChapter.airport(of: [near], located: located, moved: [near.id]) == nil)
        // A move's context group is not at an airport by its photos' positions.
        #expect(RecallAirportChapter.airport(of: [near], kind: .context, located: located) == nil)
    }
}
