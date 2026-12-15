import Foundation
import Testing
@testable import JourneyCore

struct RoadPortionPersistenceTests {
    @Test(arguments: [false, true]) func selectedSuffixReopensPartiallyReviewedAndExportsOnlyItsGeometry(straightTimeConflict: Bool) async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let s = try LibrarySession.create(at: f.library, title: "Portions")
        let osm = f.root.appendingPathComponent("Road.osm"), track = f.root.appendingPathComponent("Track.gpx")
        let coords = straightTimeConflict ? ["0","0.010","0.016","0.022"] : ["0","0.006","0.012","0.018"]
        let secondStamp = straightTimeConflict ? "00:00:14" : "00:01:10"
        let endStamp = straightTimeConflict ? "00:01:34" : "00:04:50"
        let stamps = ["00:00:00",secondStamp,straightTimeConflict ? "00:00:54" : "00:03:00",endStamp]
        let speedLimit = straightTimeConflict ? 90 : 25
        let nodes = coords.enumerated().map { "<node id='\($0.offset+1)' lat='0' lon='\($0.element)'/>" }.joined()
        try Data(("<osm>" + nodes + "<way id='8'><nd ref='1'/><nd ref='2'/><nd ref='3'/><nd ref='4'/><tag k='highway' v='primary'/><tag k='maxspeed' v='\(speedLimit)'/></way></osm>").utf8).write(to: osm)
        try Data(("<gpx><trk><trkseg>" + zip(coords,stamps).map { "<trkpt lat='0' lon='\($0)'><time>2026-06-14T\($1)Z</time></trkpt>" }.joined() + "</trkseg></trk></gpx>").utf8).write(to: track)
        let e = try await s.importEvidence(at: track)
        let trip = try await s.saveTrip(title: "Portions", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [e.id])
        let t = trip.trip.id, analysis = try await s.analyzeTrip(tripID: t), m = try #require(analysis.movements.first { $0.pointIDs.count == 4 })
        let day = try #require(TripRecallDay.days(for: trip.trip).first { $0.contains(m.start) })
        let v = try await s.previewRecallRoadSource(at: osm, tripID: t, analysisID: analysis.id, day: day, retrying: m.id)
        let part = try #require(v.timeSupportedPortions[m.id]?[.driving]?.first)
        #expect(part.start == m.start.addingTimeInterval(straightTimeConflict ? 14 : 70))
        let selected = try #require(RoadPortionSelection(preview: v, movementID: m.id, mode: .driving, firstPointID: part.firstPointID))
        let n = try await s.importNetwork(at: osm, origin: .synthetic)
        await #expect(throws: (any Error).self) { try await s.reviewRoadPortion(selected, datasetID: n.id, day: day, reason: " ") }
        #expect(try await s.routingSnapshot().proposals.isEmpty)
        let raw = try Data(contentsOf: osm)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("<osm/>".utf8)), .text(n.id.uuidString)])
        await #expect(throws: (any Error).self) { try await s.reviewRoadPortion(selected, datasetID: n.id, day: day, reason: "Corrupted source must fail") }
        let unchanged = try await s.routingSnapshot()
        #expect(unchanged.reviews.isEmpty && unchanged.proposals.isEmpty)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(raw), .text(n.id.uuidString)])
        let saved = try await s.reviewRoadPortion(selected, datasetID: n.id, day: day, reason: "Observed timing of the last three fixes")
        let again = try LibrarySession.open(at: f.library)
        let snap = try await again.routingSnapshot(), proposal = try #require(snap.proposals.first)
        #expect(proposal.id == saved.id && proposal.isPartial && proposal.points.map(\.id) == Array(m.pointIDs.dropFirst()))
        #expect(snap.review(for: saved.id)?.pathID == proposal.options.first?.id)
        #expect(try await again.recallRouteCoverage(tripID: t).records.first { $0.id == m.id }?.state == .partial)
        await #expect(throws: (any Error).self) { try await again.reviewRoadPortion(selected, datasetID: n.id, day: day, reason: "Duplicate") }
        let url = try await again.exportReviewedRoadRoute(proposalID: proposal.id, to: f.root)
        let doc = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String:Any])
        let features = try #require(doc["features"] as? [[String:Any]]); #expect(features.count == 1)
        let props = try #require(features[0]["properties"] as? [String:Any])
        // Decode the exported decimal bytes directly: NSNumber bridging can round one ULP twice.
        struct Export: Decodable {
            struct Feature: Decodable { struct Geometry: Decodable { let coordinates: [[Double]] }; let geometry: Geometry }
            let features: [Feature]
        }
        let exported = try JSONDecoder().decode(Export.self, from: Data(contentsOf: url))
        #expect(proposal.options.first?.path.geometry == part.geometry)
        #expect(exported.features.first?.geometry.coordinates == part.geometry.map { [$0.longitude,$0.latitude] })
        #expect(props["startUTC"] as? String == "2026-06-14T" + secondStamp + ".000Z" && props["endUTC"] as? String == "2026-06-14T" + endStamp + ".000Z")
        #expect(props["partialObservationSelection"] as? Bool == true && props["evidenceState"] as? String == "inferred")
        #expect(try await again.routingSnapshot().proposals.count == 1)
    }
}
