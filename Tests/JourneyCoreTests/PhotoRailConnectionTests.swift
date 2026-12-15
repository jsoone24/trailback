import Foundation
import Testing
@testable import JourneyCore

struct PhotoRailConnectionTests {
    @Test func aTransferMustFitBothTrainsAndSurvivesReopenWithoutDrawingTheWait() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, w, movement) = try await RecallTransitStageTests().setup(f, importsTimetable: false, lastObservationTime: "00:25:00")
        let folder = f.root.appendingPathComponent("Authored-GTFS")
        func write(_ rows: String, _ file: String) throws { try Data(rows.utf8).write(to: folder.appendingPathComponent(file)) }
        try write("stop_id,stop_name,stop_lat,stop_lon\nA,Origin,0,0\nB,Interchange,0.015,0.02\nC,Destination,0,0.002\n","stops.txt")
        try write("route_id,agency_id,route_short_name,route_type\nr,a,Blue,2\nb,a,Green,1\n","routes.txt")
        try write("trip_id,arrival_time,departure_time,stop_id,stop_sequence,shape_dist_traveled\nrail,09:01:00,09:01:00,A,1,0\nrail,09:10:00,09:10:00,B,2,2\nbus,09:15:00,09:15:00,B,1,0\nbus,09:25:00,09:25:00,C,2,2\n","stop_times.txt")
        try write("shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence,shape_dist_traveled\nrs,0,0,0,0\nrs,0.003,0.016,1,1\nrs,0.015,0.02,2,2\nbs,0.015,0.02,0,0\nbs,0.012,0.019,1,1\nbs,0,0.002,2,2\n","shapes.txt")
        let trip = w.revision.trip.id, analysis = try #require(w.analysis?.id), rev = w.revision.id
        func preview() async throws -> PhotoRailWindow {
            try await library.previewPhotoRailWindow(folder: folder, tripID: trip, revisionID: rev, analysisID: analysis, movementID: movement.id)
        }
        // Coordinates of A and C are close. Direct candidates cannot satisfy the far-away B endpoint.
        let rules = "from_stop_id,to_stop_id,transfer_type,min_transfer_time\nB,B,"
        for rejected in ["2,301", "3,"] {
            try write(rules + rejected + "\n", "transfers.txt")
            #expect(try await preview().candidates.isEmpty)
        }
        try write(rules + "2,300\n", "transfers.txt")
        let window = try await preview(), c = try #require(window.candidates.first)
        #expect(c.interchange == "Interchange" && c.minimumTransferSeconds == 300 && c.legs.map(\.tripID) == ["rail", "bus"])
        let feed = try LibrarySession.readTransitFolder(folder).1
        let off = TrackObservation(sourceID: UUID(), segmentID: "fixture", timestamp: c.leg.arrival.addingTimeInterval(2), coordinate: try GeoCoordinate(latitude: 0, longitude: 0), accuracyMeters: 0, origin: .photoGPS, sourcePath: "fixture")
        #expect(try PhotoRailWindow.search(feed:feed, points:[window.observations[0],off,window.observations.last!], source:"fixture").candidates.isEmpty)
        let source = try await library.importTransit(folder: folder, attribution: "Authored transfer timetable")
        let kept = try await library.keepPhotoRailCandidate(tripID: trip, revisionID: rev, analysisID: analysis, movementID: movement.id, datasetID: source.id, expectedDigest: source.contentDigest, candidateID: c.id, reason: "Compared the transfer and both scheduled lines.")
        let reopened = try LibrarySession.open(at: f.library)
        let map = try await reopened.recallMapSnapshot(tripID: trip).map
        let segments = map.layers.filter { $0.photoRailMovementID == movement.id }
        #expect(segments.map(\.geometry) == c.legs.compactMap(\.geometry))
        #expect(map.unknownSpans.contains { $0.start == c.leg.arrival && $0.end == c.lastLeg.departure })
        let url = try await reopened.exportReviewedTransitRoute(proposalID: kept.id, to: f.root)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String:Any])
        let feature = try #require((json["features"] as? [[String:Any]])?.first)
        let shape = feature["geometry"] as? [String:Any], props = feature["properties"] as? [String:Any]
        #expect((shape?["coordinates"] as? [[[Double]]])?.map(\.count) == [3,3])
        #expect(props?["transferMinimumSeconds"] as? Int == 300)
    }
}

extension PhotoRailConnectionTests {
    @Test func offsetTerminalUsesOnlyUniqueEndOfPublishedRailShape() throws {
        func pt(_ lat: Double, _ lon: Double) throws -> GeoCoordinate { try .init(latitude:lat,longitude:lon) }
        let start = try pt(0,0), mid = try pt(0,0.015), end = try pt(0,0.03)
        let station = try pt(0.0016,0.03), far = try pt(0.0022,0.03)
        func alignment(_ line: [GeoCoordinate], _ stops: [GeoCoordinate], _ rail: Bool = true) throws -> GTFSOrderedShape? {
            try GTFSOrderedShape(points: line.enumerated().map { .init(sequence:$0.offset, coordinate:$0.element, distance:nil) }, stops:stops, railTerminals:rail)
        }
        #expect(try alignment([start,mid,end],[start,station])?.slice(from:0,to:1)?.last == end)
        #expect(try alignment([start,mid,end],[start,station],false) == nil)
        #expect(try alignment([start,mid,end],[start,far]) == nil)
        #expect(try alignment([start,mid,end],[start,pt(0.0016,0.015),end]) == nil)
        #expect(try alignment([start,end,mid,end],[start,station]) == nil)
    }
}
