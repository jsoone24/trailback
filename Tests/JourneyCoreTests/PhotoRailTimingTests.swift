import Foundation
import Testing
@testable import JourneyCore

struct PhotoRailTimingTests {
    @Test func stationClockRejectsPhotoFromLaterPartOfSameTrackAndHonorsStationDwell() throws {
        var files = GTFSTests.files
        files["stops.txt"] = Data("stop_id,stop_name,stop_lat,stop_lon\nA,West,0,0\nB,Center,0,0.10\nC,East,0,0.20".utf8)
        files["trips.txt"] = Data("route_id,service_id,trip_id,shape_id\nr,s,rail,rs".utf8)
        files["shapes.txt"] = Data("shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence,shape_dist_traveled\nrs,0,0,1,0\nrs,0,0.10,2,1\nrs,0,0.20,3,2".utf8)
        let times = "trip_id,arrival_time,departure_time,stop_id,stop_sequence,shape_dist_traveled,timepoint,pickup_type,drop_off_type\nrail,09:00:00,09:00:00,A,1,0,1,0,0\nrail,09:10:00,09:20:00,B,2,1,1,1,1\nrail,09:30:00,09:30:00,C,3,2,1,0,0"
        files["stop_times.txt"] = Data(times.utf8)
        let feed = try GTFSReader.parse(files)
        let leg = try #require(try feed.scheduledLegs(from:"A",to:"C",day:.init("20260614")).first)
        func point(_ minutes: Double, _ lon: Double) throws -> TrackObservation {
            .init(sourceID: UUID(), segmentID:"test",timestamp:leg.departure.addingTimeInterval(minutes * 60),
                  coordinate:try .init(latitude:0,longitude:lon),accuracyMeters:0,origin:.photoGPS,sourcePath:"test")
        }
        func match(_ minutes: Double, _ lon: Double, using source: GTFSFeed) throws -> PhotoRailWindow {
            try PhotoRailWindow.search(feed:source,points:[point(-1,0),point(minutes,lon),point(31,0.2)],source:"fixture")
        }
        #expect(try match(5,0.18,using:feed).candidates.isEmpty)
        #expect(try match(5,0.05,using:feed).candidates.count == 1)
        #expect(try match(15,0.1,using:feed).candidates.count == 1)
        #expect(try match(15,0.05,using:feed).candidates.isEmpty)
        #expect(try match(25,0.18,using:feed).candidates.count == 1)
        files["stop_times.txt"] = Data(times.replacingOccurrences(of:"B,2,1,1,1,1",with:"B,2,1,0,1,1").utf8)
        #expect(try match(5,0.18,using:GTFSReader.parse(files)).candidates.count == 1)
    }
    @Test func publisherCoverageLimitsCalendarAndPositiveExceptions() throws {
        var files = GTFSTests.files
        files["feed_info.txt"] = Data("feed_start_date,feed_end_date\n20260614,20260614".utf8)
        files["calendar_dates.txt"] = Data("service_id,date,exception_type\ns,20260615,1".utf8)
        let feed = try GTFSReader.parse(files)
        #expect(try feed.isActive("s", day:.init("20260614")))
        #expect(try !feed.isActive("s", day:.init("20260607")))
        #expect(try !feed.isActive("s", day:.init("20260615")))
        let evening = try GTFSServiceClock.instant(day:.init("20260614"),seconds:82800,timeZoneID:feed.timeZoneID)
        #expect(try feed.outsidePublishedRailPeriod([.init(start:evening,duration:60)],latestClock:72000) == nil)
        let next = try GTFSServiceClock.instant(day:.init("20260615"),seconds:1800,timeZoneID:feed.timeZoneID)
        #expect(try feed.outsidePublishedRailPeriod([.init(start: next,duration:60)],latestClock:90000) == nil)
        #expect(try feed.outsidePublishedRailPeriod([.init(start: next,duration:60)],latestClock:72000) != nil)
        files["feed_info.txt"] = Data("feed_start_date,feed_end_date\n20260625,20260614".utf8)
        #expect(throws: (any Error).self) { try GTFSReader.parse(files) }
    }
}
