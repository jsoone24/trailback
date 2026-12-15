import Foundation
import Testing
@testable import JourneyCore

struct GTFSTests {
    static var files: [String: Data] {
        [
            "agency.txt": "agency_id,agency_name,agency_url,agency_timezone\na,Fixture,https://example.org,Asia/Seoul\n",
            "stops.txt": "stop_id,stop_name,stop_lat,stop_lon\nA,\"Station, East\",0,0\nB,Transfer,0,0.002\nC,Destination,0.002,0.002\n",
            "routes.txt": "route_id,agency_id,route_short_name,route_type\nr,a,Rail,2\nb,a,Bus,3\n",
            "trips.txt": "route_id,service_id,trip_id,shape_id\nr,s,rail,rs\nb,s,bus,bs\n",
            "stop_times.txt": "trip_id,arrival_time,departure_time,stop_id,stop_sequence,shape_dist_traveled\nrail,09:10:00,09:10:00,B,20,2\nrail,09:00:00,09:00:00,A,10,0\nbus,09:15:00,09:15:00,B,1,0\nbus,09:25:00,09:25:00,C,2,2\n",
            "shapes.txt": "shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence,shape_dist_traveled\nrs,0,0,0,0\nrs,0.001,0.001,1,1\nrs,0,0.002,2,2\nbs,0,0.002,0,0\nbs,0.001,0.003,1,1\nbs,0.002,0.002,2,2\n",
            "calendar.txt": "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\ns,0,0,0,0,0,0,1,20260606,20260706\n"
        ].mapValues { Data($0.utf8) }
    }

    @Test func pairCalendarUsesDirectedStopsAndRelevantServicesInsteadOfWholeFeedDates() throws {
        var files = Self.files
        files["feed_info.txt"] = Data("feed_publisher_name,feed_publisher_url,feed_lang,feed_start_date,feed_end_date\nFixture,https://example.org,en,20210101,20991231\n".utf8)
        files["calendar_dates.txt"] = Data("service_id,date,exception_type\ns,20260614,2\ns,20260707,1\n".utf8)
        let feed = try GTFSReader.parse(files)
        #expect(try feed.calendar(from:"A",to:"B",day:GTFSServiceDay("20260506")) == .outsidePeriod(first:"20260606",last:"20260707"))
        #expect(try feed.calendar(from:"B",to:"A",day:GTFSServiceDay("20260621")) == .noOrderedService)
        #expect(try feed.calendar(from:"A",to:"B",day:GTFSServiceDay("20260614")) == .notListedOnDay)
        #expect(try feed.calendar(from:"A",to:"B",day:GTFSServiceDay("20260707")) == .listed)
    }

    @Test func csvPreservesQuotedTextAndRejectsAmbiguousTables() throws {
        let table = try GTFSTable.parse(Data("\u{feff}id,name\r\na,\"Station, \"\"East\"\"\"\r\n".utf8))
        #expect(table.rows[0]["name"] == "Station, \"East\"")
        for text in ["id,id\na,b\n", "id,name\na\n", "id,name\na,\"unterminated", "id,name\na,\"line\nbreak\"\n", "id,name\na,tab\tvalue\n"] {
            #expect(throws: (any Error).self) { try GTFSTable.parse(Data(text.utf8)) }
        }
    }

    @Test func serviceDayUsesNoonMinusTwelveAcrossDSTAndAcceptsBeyond24() throws {
        #expect(try GTFSServiceClock.seconds("25:10:00") == 90_600)
        #expect(throws: (any Error).self) { try GTFSServiceClock.seconds("24:61:00") }
        #expect(throws: (any Error).self) { try GTFSServiceClock.seconds("9:1:01") }
        #expect(throws: (any Error).self) { try GTFSServiceDay("20260230") }
        #expect(throws: (any Error).self) { try JSONDecoder().decode(GTFSServiceDay.self, from: Data("\"20260230\"".utf8)) }
        let roundTrip = try GTFSServiceDay("20260614")
        #expect(try JSONDecoder().decode(GTFSServiceDay.self, from: JSONEncoder().encode(roundTrip)) == roundTrip)
        let day = try GTFSServiceDay("20260308")
        let noon = try GTFSServiceClock.instant(day: day, seconds: 43_200, timeZoneID: "America/New_York")
        #expect(ISO8601DateFormatter().string(from: noon) == "2026-03-08T16:00:00Z")
        let autumnNoon = try GTFSServiceClock.instant(day: GTFSServiceDay("20261101"), seconds: 43_200, timeZoneID: "America/New_York")
        #expect(ISO8601DateFormatter().string(from: autumnNoon) == "2026-11-01T17:00:00Z")
        let afterMidnight = try GTFSServiceClock.instant(day: GTFSServiceDay("20260614"), seconds: 90_600, timeZoneID: "Etc/GMT-9")
        #expect(ISO8601DateFormatter().string(from: afterMidnight) == "2026-06-14T16:10:00Z")
    }

    @Test func scheduledRailAndBusKeepCurvedShapesAndCalendarMeaning() throws {
        let feed = try GTFSReader.parse(Self.files)
        #expect(feed.stops["A"]?.name == "Station, East")
        let rail = try #require(try feed.scheduledLegs(from: "A", to: "B", day: GTFSServiceDay("20260614")).first)
        let bus = try #require(try feed.scheduledLegs(from: "B", to: "C", day: GTFSServiceDay("20260614")).first)
        #expect(rail.mode == .rail && bus.mode == .bus)
        #expect(rail.arrival <= bus.departure)
        #expect(ISO8601DateFormatter().string(from: rail.departure) == "2026-06-14T00:00:00Z")
        #expect(rail.geometry?.count == 3 && rail.geometry?[1].latitude == 0.001)
        #expect(rail.evidenceState == .inferred)
        let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(rail)) as? [String: Any])
        #expect(encoded["evidenceState"] as? String == "inferred")
        #expect(try feed.scheduledLegs(from: "A", to: "B", day: GTFSServiceDay("20260615")).isEmpty)
        #expect(try feed.scheduledLegs(from: "B", to: "A", day: GTFSServiceDay("20260614")).isEmpty)
    }

    @Test func exceptionsOverrideWeeklyServiceAndFrequencyTripsStayUnscheduled() throws {
        var files = Self.files
        files["calendar_dates.txt"] = Data("service_id,date,exception_type\ns,20260614,2\ns,20260615,1\n".utf8)
        files["frequencies.txt"] = Data("trip_id,start_time,end_time,headway_secs\nrail,08:00:00,12:00:00,600\n".utf8)
        let feed = try GTFSReader.parse(files)
        #expect(try feed.scheduledLegs(from: "A", to: "B", day: GTFSServiceDay("20260615")).isEmpty)
        #expect(feed.trips["rail"] != nil && !feed.warnings.isEmpty)
        #expect(try feed.scheduledLegs(from: "B", to: "C", day: GTFSServiceDay("20260614")).isEmpty)
        #expect(try feed.scheduledLegs(from: "B", to: "C", day: GTFSServiceDay("20260615")).count == 1)
        files.removeValue(forKey: "calendar.txt")
        #expect(try GTFSReader.parse(files).scheduledLegs(from: "B", to: "C", day: GTFSServiceDay("20260615")).count == 1)
    }

    @Test func shapeDistanceClipsInteriorSegmentsAndMissingAlignmentStaysUnknown() throws {
        var files = Self.files
        files["stop_times.txt"] = Data("trip_id,arrival_time,departure_time,stop_id,stop_sequence,shape_dist_traveled\nrail,09:00:00,09:00:00,A,1,0.5\nrail,09:10:00,09:10:00,B,2,1.5\n".utf8)
        let feed = try GTFSReader.parse(files)
        let leg = try #require(try feed.scheduledLegs(from: "A", to: "B", day: GTFSServiceDay("20260614")).first)
        #expect(leg.geometry?.count == 3)
        #expect(abs((leg.geometry?.first?.longitude ?? 0) - 0.0005) < 0.000001)
        files["shapes.txt"] = Data("shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence\nrs,0,0,0\nrs,0.001,0.001,1\nrs,0,0.002,2\nbs,0,0.002,0\nbs,0.002,0.002,1\n".utf8)
        #expect(try GTFSReader.parse(files).scheduledLegs(from: "A", to: "B", day: GTFSServiceDay("20260614")).first?.geometry == nil)
    }

    @Test func optionalDistancesUsePublishedShapeOnlyWhenStopsMatchInOrder() throws {
        var files = Self.files
        files["stops.txt"] = Data("stop_id,stop_name,stop_lat,stop_lon\nA,East,0.0005,0.0005\nB,West,0.0005,0.0015\n".utf8)
        files["trips.txt"] = Data("route_id,service_id,trip_id,shape_id\nr,s,rail,rs\n".utf8)
        files["stop_times.txt"] = Data("trip_id,arrival_time,departure_time,stop_id,stop_sequence\nrail,09:00:00,09:00:00,A,1\nrail,09:10:00,09:10:00,B,2\n".utf8)
        func leg(_ vertices: String) throws -> GTFSScheduledLeg {
            var input = files
            input["shapes.txt"] = Data(("shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence\n" + vertices).utf8)
            return try #require(try GTFSReader.parse(input).scheduledLegs(from: "A", to: "B", day: GTFSServiceDay("20260614")).first)
        }
        let candidate = try leg("rs,0,0,0\nrs,0.001,0.001,1\nrs,0,0.002,2\n")
        let path = try #require(candidate.geometry)
        #expect(path.count == 3 && path[1].latitude == 0.001)
        #expect(abs(path.first!.longitude - 0.0005) < 0.000001)
        #expect(abs(path.last!.longitude - 0.0015) < 0.000001)
        #expect(candidate.evidenceState == .inferred)
        #expect(candidate.assumptions.contains { $0.contains("stop sequence") })
        #expect(try leg("rs,0,0.002,0\nrs,0.001,0.001,1\nrs,0,0,2\n").geometry == nil)
        #expect(try leg("rs,1,0,0\nrs,1,0.002,1\n").geometry == nil)
        #expect(try leg("rs,0,0,0\nrs,0.001,0.001,1\nrs,0,0.002,2\nrs,-0.003,0.001,3\nrs,0,0,4\nrs,0.001,0.001,5\nrs,0,0.002,6\n").geometry == nil)
    }

    @Test func invalidReferencesDatesSequencesAndCoordinatesRejectWithoutGuessing() throws {
        let corruptions = [
            ("trips.txt", "r,s,rail,rs", "missing,s,rail,rs"),
            ("agency.txt", "Asia/Seoul", "Invalid/Zone"),
            ("calendar.txt", "20260706", "20260230"),
            ("shapes.txt", "rs,0,0.002,2,2", "rs,0,0.002,2,0.5"),
            ("stop_times.txt", "09:10:00,09:10:00", "08:00:00,08:00:00"),
            ("stops.txt", "A,\"Station, East\",0,0", "A,\"Station, East\",91,0")
        ]
        for (file, before, after) in corruptions {
            var files = Self.files
            files[file] = Data(String(decoding: files[file]!, as: UTF8.self).replacingOccurrences(of: before, with: after).utf8)
            #expect(throws: (any Error).self) { try GTFSReader.parse(files) }
        }
    }
    @Test func transferMinimumAndSpecificProhibitionConstrainMixedModeConnection() throws {
        var files = Self.files
        files["transfers.txt"] = Data("from_stop_id,to_stop_id,transfer_type,min_transfer_time\nB,B,2,300\n".utf8)
        var feed = try GTFSReader.parse(files)
        let day = try GTFSServiceDay("20260614")
        let rail = try #require(try feed.scheduledLegs(from: "A", to: "B", day: day).first)
        let bus = try #require(try feed.scheduledLegs(from: "B", to: "C", day: day).first)
        #expect(feed.connection(arriving: rail, departing: bus)?.minimumSeconds == 300)
        files["transfers.txt"] = Data("from_stop_id,to_stop_id,transfer_type,min_transfer_time,from_trip_id,to_trip_id\nB,B,2,301,,\nB,B,2,120,rail,bus\n".utf8)
        feed = try GTFSReader.parse(files)
        let mixed = try #require(feed.connection(arriving: rail, departing: bus))
        #expect(mixed.legs.map(\.mode) == [.rail, .bus])
        #expect(mixed.minimumSeconds == 120 && mixed.evidenceState == .inferred)
        files["transfers.txt"] = Data("from_stop_id,to_stop_id,transfer_type,min_transfer_time,from_trip_id,to_trip_id\nB,B,2,120,,\nB,B,3,,rail,bus\n".utf8)
        #expect(try GTFSReader.parse(files).connection(arriving: rail, departing: bus) == nil)
        files["transfers.txt"] = Data("from_stop_id,to_stop_id,transfer_type,min_transfer_time\nB,B,2,301\n".utf8)
        #expect(try GTFSReader.parse(files).connection(arriving: rail, departing: bus) == nil)
    }
    @Test func stationTransferRulesCoverPlatformsAndAmbiguousOverridesStayUnknown() throws {
        var files = Self.files
        files["stops.txt"] = Data("stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station\nA,Origin,0,0,0,\nS,Station,0,0.002,1,\nB,Platform,0,0.002,0,S\nC,Destination,0.002,0.002,0,\n".utf8)
        files["transfers.txt"] = Data("from_stop_id,to_stop_id,transfer_type\nS,S,3\n".utf8)
        var feed = try GTFSReader.parse(files)
        let day = try GTFSServiceDay("20260614")
        let rail = try #require(try feed.scheduledLegs(from: "A", to: "B", day: day).first)
        let bus = try #require(try feed.scheduledLegs(from: "B", to: "C", day: day).first)
        #expect(feed.connection(arriving: rail, departing: bus) == nil)
        files["transfers.txt"] = Data("from_stop_id,to_stop_id,transfer_type,min_transfer_time,from_trip_id,to_trip_id\nS,S,3,,,\nB,B,2,120,rail,bus\n".utf8)
        feed = try GTFSReader.parse(files)
        #expect(feed.connection(arriving: rail, departing: bus) != nil)
        files["transfers.txt"] = Data("from_stop_id,to_stop_id,transfer_type,min_transfer_time,from_trip_id,to_trip_id\nB,B,2,120,rail,bus\nB,B,3,,rail,bus\n".utf8)
        #expect(try GTFSReader.parse(files).connection(arriving: rail, departing: bus) == nil)
    }
}
