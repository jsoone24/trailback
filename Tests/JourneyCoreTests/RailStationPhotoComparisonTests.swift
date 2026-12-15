import Foundation
import Testing
@testable import JourneyCore

struct RailStationPhotoComparisonTests {
    @Test func outOfDateServiceIsNotAnItineraryAndOnlyLocalPhotosAreContext() throws {
        var files = GTFSTests.files
        files["stops.txt"] = Data("stop_id,stop_name,stop_lat,stop_lon\nA,Terminal,0,0\nB,Other terminal,0,0.04\nC,Third,1,1\n".utf8)
        files["feed_info.txt"] = Data("feed_start_date,feed_end_date\n20261101,20261130\n".utf8)
        let feed = try GTFSReader.parse(files), stations = try PhotoRailStations(feed)
        let a = TripTests.start, b = a.addingTimeInterval(3600)
        let ca = try GeoCoordinate(latitude:0,longitude:0), cb = try GeoCoordinate(latitude:0,longitude:0.04)
        let aid = UUID(), bid = UUID()
        func point(_ c:GeoCoordinate,_ t:Date,_ id:UUID) -> TrackObservation {
            .init(sourceID:UUID(),segmentID:"synthetic",timestamp:t,coordinate:c,accuracyMeters:10,origin:.photoGPS,sourcePath:"photos/\(id)/embeddedGPS")
        }
        let pts = [point(ca,a,aid),point(cb,b,bid)]
        let full = DateInterval(start:a,end:b), bounds = try #require(stations.observedWindow(pts))
        let pair = try #require(RailStationPhotoComparison.find(points:pts,stations:stations,bounds:bounds,intervals:[full],
                movement:UUID(),digest:"test",source:"newer station list",zone:feed.timeZoneID,outsidePeriod:true))
        let check = try PhotoRailWindow.search(feed:feed,points:pts,source:"newer station list")
        #expect(check.candidates.isEmpty && check.scheduleConflict == nil && pair.first.photoID == aid && pair.last.photoID == bid)
        #expect(RailStationPhotoComparison.find(points:pts,stations:stations,bounds:bounds,
            intervals:[.init(start:b.addingTimeInterval(-60),end:b)],movement:UUID(),digest:"test",source:"test",zone:feed.timeZoneID,outsidePeriod:true) == nil)
        func photo(_ t:Date,_ c:GeoCoordinate,_ basis:TripPhotoMoment.LocationBasis = .embedded,_ id:UUID = UUID()) -> TripPhotoMoment {
            .init(photoID:id,time:t,coordinate:c,locationBasis:basis,clockRevisionID:nil,locationRevisionID:nil)
        }
        let near = photo(a.addingTimeInterval(-120),ca), nearEnd = photo(b.addingTimeInterval(100),cb)
        let changed = photo(a,ca)
        let photos = [nearEnd,photo(a,ca,.embedded,aid),photo(a.addingTimeInterval(-1801),ca),changed,
            photo(a,cb),photo(a,ca,.humanAnchor),photo(a.addingTimeInterval(5),ca),near]
        #expect(pair.nearbyPhotos(in:photos,atStart:true,excluding:[changed.id]).map(\.id) == [near.id])
        #expect(pair.nearbyPhotos(in:photos,atStart:false,excluding:[]).map(\.id) == [nearEnd.id])
    }
}
