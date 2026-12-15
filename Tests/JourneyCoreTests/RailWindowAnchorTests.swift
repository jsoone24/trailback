import Foundation
import Testing
@testable import JourneyCore

struct RailWindowAnchorTests {
    @Test func hotelAndDestinationStayInTheReviewWhenMiddleRecordsAnchorTheTrain() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let lib = try LibrarySession.create(at: f.library, title: "Interior station observations")
        let schedule = f.root.appendingPathComponent("Metro")
        try FileManager.default.createDirectory(at: schedule, withIntermediateDirectories: false)
        var files = GTFSTests.files
        files["stops.txt"] = Data("stop_id,stop_name,stop_lat,stop_lon\nA,West,0,0\nB,East,0,0.009\n".utf8)
        files["trips.txt"] = Data("route_id,service_id,trip_id,shape_id\nr,s,early,rs\nr,s,ride,rs\n".utf8)
        files["stop_times.txt"] = Data("trip_id,arrival_time,departure_time,stop_id,stop_sequence,shape_dist_traveled\nearly,09:02:00,09:02:00,A,1,0\nearly,09:06:00,09:06:00,B,2,2\nride,09:05:00,09:05:00,A,1,0\nride,09:07:00,09:07:00,B,2,2\n".utf8)
        files["shapes.txt"] = Data("shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence,shape_dist_traveled\nrs,0,0,0,0\nrs,0.001,0.005,1,1\nrs,0,0.009,2,2\n".utf8)
        for (name,data) in files { try data.write(to:schedule.appendingPathComponent(name)) }
        let src = try await lib.importTransit(folder:schedule, attribution:"Synthetic rail schedule")
        let gpx = f.root.appendingPathComponent("walk-rail-walk.gpx")
        let records = [("00","-0.009"),("04","0"),("08","0.009"),("12","0.018")]
        try Data(("<gpx><trk><trkseg>"+records.map { "<trkpt lat='0' lon='\($0.1)'><time>2026-06-14T00:\($0.0):00Z</time></trkpt>" }.joined()+"</trkseg></trk></gpx>").utf8).write(to:gpx)
        let evidence = try await lib.importEvidence(at:gpx)
        let rev = try await lib.saveTrip(title:"Station approach",start:TripTests.start,end:TripTests.start.addingTimeInterval(900),timeZoneID:"Asia/Seoul",photoIDs:[],evidenceSourceIDs:[evidence.id])
        let a = try await lib.analyzeTrip(tripID:rev.trip.id), m = try #require(a.movements.first { $0.pointIDs.count == 4 })
        let result = try await lib.discoverPhotoRail(tripID:rev.trip.id,revisionID:rev.id,analysisID:a.id,intervals:[.init(start:m.start,end:m.end)])
        #expect(result.matches.map(\.id.movement) == [m.id] && result.matches.first?.optionCount == 1)
        let w = try await lib.previewPhotoRailWindow(datasetID:src.id,tripID:rev.trip.id,revisionID:rev.id,analysisID:a.id,movementID:m.id)
        let c = try #require(w.candidates.first)
        #expect(c.leg.tripID == "ride" && c.before == 300 && c.after == 300)
        #expect(w.anchorRecord(boarding:true)?.id == m.pointIDs[1] && w.anchorRecord(boarding:false)?.id == m.pointIDs[2])
        #expect(w.accessEvidence(candidateID:c.id,side:.approach)?.points.map(\.id) == Array(m.pointIDs.prefix(2)))
        #expect(w.accessEvidence(candidateID:c.id,side:.egress)?.points.map(\.id) == Array(m.pointIDs.suffix(2)))
        let feed = try GTFSReader.parse(files), points = w.observations
        func altered(_ timestamp: Date, _ lon: Double) throws -> TrackObservation {
            .init(sourceID:UUID(),segmentID:"fixture",timestamp:timestamp,coordinate:try .init(latitude:0,longitude:lon),accuracyMeters:0,origin:.photoGPS,sourcePath:"fixture")
        }
        let teleport = try altered(points[1].timestamp.addingTimeInterval(-1), -0.05)
        #expect(try PhotoRailWindow.search(feed:feed,points:[teleport]+points.dropFirst(),source:"fixture").candidates.isEmpty)
        let during = try altered(c.leg.departure.addingTimeInterval(30),0.07)
        #expect(try PhotoRailWindow.search(feed:feed,points:[points[0],points[1],during,points[2],points[3]],source:"fixture").candidates.isEmpty)
        let kept = try await lib.keepPhotoRailCandidate(tripID:rev.trip.id,revisionID:rev.id,analysisID:a.id,movementID:m.id,datasetID:src.id,expectedDigest:src.contentDigest,candidateID:c.id,reason:"Compared the interior observations")
        #expect(kept.stationAnchors == w.stationAnchors && kept.observations == points)
        let reopened = try LibrarySession.open(at:f.library)
        let map = try await reopened.recallMapSnapshot(tripID:rev.trip.id).map
        let gaps = map.unknownSpans.filter { $0.photoRailMovementID == m.id }
        #expect(map.layers.filter { $0.photoRailMovementID == m.id }.map(\.geometry) == c.legs.compactMap(\.geometry))
        #expect(gaps.count == 2 && gaps.contains { $0.start == m.start && $0.end == c.leg.departure } && gaps.contains { $0.start == c.leg.arrival && $0.end == m.end })
        let url = try await reopened.exportReviewedTransitRoute(proposalID:kept.id,to:f.root)
        let json = try #require(try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? [String:Any])
        let props = try #require((json["features"] as? [[String:Any]])?.first?["properties"] as? [String:Any])
        #expect(props["boardingObservationID"] as? String == m.pointIDs[1].uuidString && props["alightingObservationID"] as? String == m.pointIDs[2].uuidString)
        #expect(props["secondsBeforeDeparture"] as? Double == 300 && props["secondsAfterArrival"] as? Double == 300)
    }
}

extension RailWindowAnchorTests {
    @Test func aTrainThatAlreadyLeftIsAnExplanationNeverAMappableCandidate() throws {
        var files = GTFSTests.files
        files["stops.txt"] = Data("stop_id,stop_name,stop_lat,stop_lon\nA,Origin,0,0\nB,Destination,0,0.02\nC,Third,0.03,0.02\n".utf8)
        let feed = try GTFSReader.parse(files), day = try GTFSServiceDay("20260614")
        let leg = try #require(try feed.scheduledLegs(from:"A",to:"B",day:day).first)
        func point(_ date: Date,_ lon: Double) throws -> TrackObservation {
            .init(sourceID:UUID(),segmentID:"fixture",timestamp:date,coordinate:try .init(latitude:0,longitude:lon),accuracyMeters:0,origin:.photoGPS,sourcePath:"fixture")
        }
        let start = try point(leg.departure.addingTimeInterval(120),0), end = try point(leg.arrival.addingTimeInterval(-60),0.02)
        let trial = try PhotoRailWindow.search(feed:feed, points:[start,end],source:"Authored schedule")
        let conflict = try #require(trial.scheduleConflict)
        #expect(trial.candidates.isEmpty && conflict.earlySeconds == 120 && conflict.lateSeconds == 60 && conflict.source == "Authored schedule")
        // Inside the time bracket the bad geometry must not become a clock warning.
        let bracket = try PhotoRailWindow.search(feed:feed,points:[point(leg.departure,0),point(leg.arrival,0.02)],source:"fixture")
        #expect(bracket.candidates.isEmpty && bracket.scheduleConflict == nil)
        let following = try PhotoRailWindow.search(feed:feed,points:[point(leg.arrival.addingTimeInterval(3700),0),point(leg.arrival.addingTimeInterval(3900),0.02)],source:"fixture")
        #expect(following.candidates.isEmpty && following.scheduleConflict == nil)
    }
}

extension RailWindowAnchorTests {
    @Test func offLineStopAfterAlightingDoesNotEraseTheVerifiedRailSection() throws {
        var files = GTFSTests.files
        files["stops.txt"] = Data("stop_id,stop_name,stop_lat,stop_lon\nA,Terminal,0.001,0\nB,Intermediate,0,0.015\nC,Destination,0,0.03\nD,Remote,1,1\n".utf8)
        files["trips.txt"] = Data("route_id,service_id,trip_id,shape_id\nr,s,ride,rs\n".utf8)
        files["stop_times.txt"] = Data("trip_id,arrival_time,departure_time,stop_id,stop_sequence\nride,09:00:00,09:00:00,A,1\nride,09:05:00,09:05:00,B,2\nride,09:12:00,09:12:00,C,3\nride,11:00:00,11:00:00,D,4\n".utf8)
        files["shapes.txt"] = Data("shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence\nrs,0,0,1\nrs,0.001,0.007,2\nrs,0,0.015,3\nrs,0.002,0.023,4\nrs,0,0.03,5\nrs,0,0.04,6\n".utf8)
        let day = try GTFSServiceDay("20260614")
        func shape(_ from: String, _ to: String) throws -> [GeoCoordinate]? {
            try GTFSReader.parse(files).scheduledLegs(from:from,to:to,day:day).first?.geometry
        }
        let section = try #require(try shape("A","C"))
        #expect(section.count == 5 && section.first?.latitude == 0 && section.last?.longitude == 0.03)
        #expect(try shape("A","D") == nil)
        // A bad in-ride stop cannot be dropped.
        let good = files["stops.txt"]!
        files["stops.txt"] = Data(String(decoding:good,as:UTF8.self).replacingOccurrences(of:"Intermediate,0,",with:"Intermediate,0.004,").utf8)
        #expect(try shape("A","C") == nil)
        // A selected stop is repeated outside this section. Do not guess the passage.
        files["stops.txt"] = good
        files["stop_times.txt"]!.append(Data("ride,11:10:00,11:10:00,B,5\n".utf8))
        #expect(try shape("A","C") == nil)
    }
}
