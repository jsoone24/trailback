import Foundation
import Testing
@testable import JourneyCore

struct AirportRepeatedPositionTests {
    typealias Clock = AirportPhotoClockComparison
    private func setup(arrival: Bool = false) throws -> (Clock, [Clock.Photo], [UUID: PhotoMetadata]) {
        let start = Date(timeIntervalSince1970: 10000)
        let airport = try GeoCoordinate(latitude: 10, longitude: 20), far = try GeoCoordinate(latitude: -10, longitude: -20)
        func location(_ n: Int) throws -> GeoCoordinate { try GeoCoordinate(latitude: 10 + 0.0001 * Double(n), longitude: 20) }
        func capture(_ t: Int, _ n: Int) throws -> Clock.Photo {
            .init(id: UUID(), time: start.addingTimeInterval(Double(arrival ? 6000 - t : t)), coordinate: try location(n))
        }
        let group = try [capture(0,2),capture(60,1),capture(180,0),capture(2000,0),capture(2100,0)]
        let keys = ["B","A","A","A","A"], offsets = ["+03:00","+03:00","+03:00","+03:00","-02:00"]
        var metadata: [UUID: PhotoMetadata] = [:]
        for (i,p) in group.enumerated() {
            metadata[p.id] = .init(capturedAt: nil, timezoneOffset: offsets[i], camera: keys[i], lens: nil,
              width: 10, height: 10, orientation: 1, latitude: p.coordinate.latitude, longitude: p.coordinate.longitude)
        }
        let a = AirportPlace(id:"A",iata:"AAA",name:"Example A",coordinate:airport,country:"",type:"large_airport",scheduledService:true)
        let b = AirportPlace(id:"B",iata:"BBB",name:"Example B",coordinate:far,country:"",type:"large_airport",scheduledService:true)
        let other = Clock.Photo(id: UUID(), time: start.addingTimeInterval(arrival ? 3800 : 2200), coordinate: far)
        let near = Clock.Stop(airport: a, photos: group.sorted { $0.time < $1.time }), remote = Clock.Stop(airport:b, photos:[other])
        return (.init(id:"test",first:arrival ? remote : near,second:arrival ? near : remote,separationMeters:4_000_000,recordedSeconds:100),group,metadata)
    }

    @Test(arguments: [false,true]) func comparesOnlyConsecutivePositionsAtTheConflictingBoundary(arrival: Bool) throws {
        let (issue, group, meta) = try setup(arrival:arrival)
        let side: Clock.Boundary = arrival ? .arrival : .departure
        let hint = try #require(issue.repeatedPosition(at:side,metadata:meta))
        #expect(Set(hint.photos.map(\.id)) == Set(group.suffix(3).map(\.id)))
        #expect(hint.photos.first!.time < hint.photos.last!.time)
        #expect(hint.alternative?.id == group[1].id && hint.corroboratingPhoto?.id == group[0].id)
        #expect(hint.offsets == (arrival ? ["-02:00","+03:00"] : ["+03:00","-02:00"]))
        #expect(issue.repeatedPosition(at:side,metadata:meta,excluding:[group[3].id]) == nil)
        var changed = meta
        changed[group[4].id] = meta[group[1].id]
        #expect(issue.repeatedPosition(at:side,metadata:changed) == nil)
        changed = meta; changed[group[3].id] = nil
        #expect(issue.repeatedPosition(at:side,metadata:changed) == nil)
        let pair = try #require(issue.compare(firstPhotoID:nil,secondPhotoID:nil))
        #expect(pair.conflictsWithDistance && pair.seconds == 100)
    }

    @Test func shortBurstMixedModelsAndMissingOffsetAreNotATimeZoneChange() throws {
        let (issue, group, meta) = try setup()
        var photos = group
        photos[2] = .init(id:group[2].id,time:group[3].time.addingTimeInterval(-1),coordinate:group[2].coordinate)
        let short = Clock(id:"burst",first:.init(airport:issue.first.airport,photos:photos),second:issue.second,
            separationMeters:issue.separationMeters,recordedSeconds:100)
        #expect(short.repeatedPosition(at:.departure,metadata:meta) == nil)
        var mixed = meta
        func changed(_ i:Int, model:String, offset:String?) -> PhotoMetadata {
            .init(capturedAt:nil,timezoneOffset:offset,camera:model,lens:nil,width:10,height:10,orientation:1,
                latitude:group[i].coordinate.latitude,longitude:group[i].coordinate.longitude)
        }
        mixed[group[3].id]=changed(3,model:"B",offset:"+03:00")
        #expect(issue.repeatedPosition(at:.departure,metadata:mixed) == nil)
        var noOffset = meta; noOffset[group[4].id]=changed(4,model:"A",offset:"unknown")
        let run = try #require(issue.repeatedPosition(at:.departure,metadata:noOffset))
        #expect(run.offsets == ["+03:00"])
    }

    @Test func intervalIncludesUnlocatedPhotosWithoutAssigningPositionsOrIncludingItsEndpoints() throws {
        let (issue,group,_) = try setup()
        let pair = try #require(issue.compare(firstPhotoID: group[1].id,secondPhotoID: nil))
        func moment(_ time: Date?) -> TripPhotoMoment {
            .init(photoID:UUID(),time:time,coordinate:nil,locationBasis:.unknown,clockRevisionID:nil,locationRevisionID:nil)
        }
        let a = moment(pair.first.time.addingTimeInterval(1)), b = moment(pair.second.time.addingTimeInterval(-1))
        let excluded = moment(a.time), undated = moment(nil), atEndpoint = moment(pair.first.time)
        let middle = pair.interveningPhotos(in:[b,excluded,undated,a,atEndpoint],excluding:[excluded.id])
        #expect(middle.map(\.id) == [a.id,b.id] && middle.allSatisfy { $0.coordinate == nil })
    }
    @Test func airportMapGroupsOnlyLocalEmbeddedPositionsDuringSelectedInterval() throws {
        let (issue, group, _) = try setup()
        let pair = try #require(issue.compare(firstPhotoID: group[1].id, secondPhotoID: nil))
        let site = group[1].coordinate, here = issue.first.airport, elsewhere = issue.second.airport.coordinate
        func photo(_ seconds: Double, _ coordinate: GeoCoordinate?, _ embedded: Bool = true) -> TripPhotoMoment {
            .init(photoID: UUID(), time: pair.first.time.addingTimeInterval(seconds), coordinate: coordinate,
                  locationBasis: embedded ? .embedded : .unknown, clockRevisionID: nil, locationRevisionID: nil)
        }
        let first = photo(0, site), last = photo(pair.seconds, site), changed = photo(4, site)
        let records = [last, photo(3, nil), photo(4, elsewhere), photo(5, site, false), changed,
                       photo(-1, site), photo(pair.seconds + 1, site), first]
        let sites = AirportComparisonPhotoSite.sites(near: here, pair: pair, separation: issue.separationMeters,
                                                    moments: records, excluding: [changed.id])
        #expect(sites.count == 1)
        #expect(sites.first?.photoIDs == [first.id, last.id])
        #expect(sites.first?.coordinate == site && sites.first?.firstTime == first.time)
    }
}
