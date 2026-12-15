import Foundation
import Testing
@testable import JourneyCore

struct PhotoRailAccessTests {
    @Test func accessAndEgressDoNotRouteToTimetableStopsOrAcrossTheRide() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let lib = try LibrarySession.create(at: f.library, title: "Rail connections")
        let gtfs = f.root.appendingPathComponent("Schedule")
        try FileManager.default.createDirectory(at: gtfs, withIntermediateDirectories: false)
        var files = GTFSTests.files
        files["stop_times.txt"] = Data("trip_id,arrival_time,departure_time,stop_id,stop_sequence,shape_dist_traveled\nrail,09:04:00,09:04:00,A,1,0\nrail,09:08:00,09:08:00,B,2,2\nbus,09:15:00,09:15:00,B,1,0\nbus,09:25:00,09:25:00,C,2,2\n".utf8)
        for (name, data) in files { try data.write(to: gtfs.appendingPathComponent(name)) }
        let tracks = [("00:00", "-0.004"), ("02:00", "-0.002"), ("09:00", "0.0035"), ("11:00", "0.0055")]
        let gpx = f.root.appendingPathComponent("GPS.gpx")
        let samples = tracks.map { "<trkpt lat='0' lon='\($0.1)'><time>2026-06-14T00:\($0.0)Z</time></trkpt>" }.joined()
        try Data(("<gpx><trk><trkseg>" + samples + "</trkseg></trk></gpx>").utf8).write(to: gpx)
        let source = try await lib.importEvidence(at: gpx)
        let t = try await lib.saveTrip(title: "Metro", start: TripTests.start, end: TripTests.start.addingTimeInterval(1200), timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: [source.id])
        let a = try await lib.analyzeTrip(tripID: t.trip.id)
        let m = try #require(a.movements.first { $0.pointIDs.count == 4 })
        let w = try await lib.previewPhotoRailWindow(folder: gtfs, tripID: t.trip.id, revisionID: t.id, analysisID: a.id, movementID: m.id)
        let c = try #require(w.candidates.first)
        let osm = f.root.appendingPathComponent("Station-streets.osm")
        let nodes = tracks.enumerated().map { "<node id='\($0.offset+1)' lat='0' lon='\($0.element.1)'/>" }.joined()
        let ways = "<node id='5' lat='0.0002' lon='-0.003'/><way id='7'><nd ref='1'/><nd ref='5'/><nd ref='2'/><tag k='highway' v='footway'/></way><way id='8'><nd ref='3'/><nd ref='4'/><tag k='highway' v='residential'/><tag k='access' v='private'/></way>"
        try Data(("<osm>" + nodes + ways + "</osm>").utf8).write(to: osm)
        let roads = try await lib.importNetwork(at: osm, origin: .synthetic)
        func preview(_ side: RailAccessSide) async throws -> [RailAccessRoad] {
            try await lib.previewRailAccessRoads(tripID: t.trip.id, revisionID: t.id, analysisID: a.id, movementID: m.id, window: w, candidateID: c.id, side: side, datasetID: roads.id)
        }
        let approach = try await preview(.approach)
        #expect(approach.map(\.path.mode) == [.walking])
        let walk = try #require(approach.first)
        #expect(walk.path.geometry.count == 3 && walk.path.geometry.last?.longitude == -0.002)
        #expect(walk.end < c.leg.departure && walk.path.geometry.last != c.leg.geometry?.first)
        #expect(w.accessEvidence(candidateID: c.id, side: .egress)?.points.count == 2)
        #expect(try await preview(.egress).isEmpty)
        #expect(try await lib.routingSnapshot().proposals.isEmpty)
        #expect(try await lib.transitRouteSnapshot().proposals.isEmpty)
        let timetable = try await lib.importTransit(folder: gtfs, attribution: "Authored schedule")
        func keep(_ access: [RailAccessRoad]) async throws -> TransitRouteProposal {
            try await lib.keepPhotoRailCandidate(tripID: t.trip.id, revisionID: t.id, analysisID: a.id, movementID: m.id,
                datasetID: timetable.id, expectedDigest: timetable.contentDigest, candidateID: c.id, reason: "Compared the timed walking evidence", accessRoads: access)
        }
        await #expect(throws: (any Error).self) { try await keep([walk, walk]) }
        let kept = try await keep([walk])
        let reopened = try LibrarySession.open(at: f.library)
        let map = try await reopened.recallMapSnapshot(tripID: t.trip.id).map
        let pieces = map.layers.filter { $0.photoRailMovementID == m.id }
        #expect(pieces.count == 2)
        #expect(pieces.contains { $0.transportMode == "walking" && $0.end == walk.end && $0.geometry == walk.path.geometry && $0.observationIDs == walk.observationIDs })
        #expect(map.unknownSpans.contains { $0.start == walk.end && $0.end == c.leg.departure })
        #expect(map.unknownSpans.contains { $0.start == c.leg.arrival && $0.end == m.end })
        let file = try await reopened.exportReviewedTransitRoute(proposalID: kept.id, to: f.root)
        let collection = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let features = try #require(collection["features"] as? [[String: Any]])
        #expect(features.count == 2 && (features[1]["properties"] as? [String: Any])?["datasetSHA256"] as? String == roads.contentDigest)
        _ = try await keep([])
        #expect(try await reopened.recallMapSnapshot(tripID: t.trip.id).map.layers.filter { $0.photoRailMovementID == m.id }.count == 1)
    }
}
