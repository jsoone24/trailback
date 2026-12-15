import Foundation
import Testing
@testable import JourneyCore

struct RetainedRoadGapTests {
    @Test(arguments: [false, true])
    func anUnmatchedMiddleFixNeverJoinsTheTwoSides(privateExit: Bool) async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let session = try LibrarySession.create(at: f.library, title: "Generated road gap")
        let track = f.root.appendingPathComponent("Samples.gpx")
        let road = f.root.appendingPathComponent("Local.osm")
        let coordinates = [(0.0,0.0),(0,0.002),(0.0013,0.004),(0,0.006),(0,0.008)]
        let gpx = coordinates.enumerated().map { i, p in
            "<trkpt lat='\(p.0)' lon='\(p.1)'><time>2026-06-14T00:0\(i * 2):00Z</time></trkpt>"
        }.joined()
        try Data(("<gpx><trk><trkseg>" + gpx + "</trkseg></trk></gpx>").utf8).write(to: track)
        let nodes = [(0.0,0.0),(0.0002,0.001),(0,0.002),(0,0.006),(0.0002,0.007),(0,0.008)]
        let osm = nodes.enumerated().map { i, p in "<node id='\(i+1)' lat='\(p.0)' lon='\(p.1)'/>" }.joined()
        let access = privateExit ? "<tag k='access' v='private'/>" : ""
        try Data(("<osm>" + osm + "<way id='8'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way>" +
            "<way id='9'><nd ref='4'/><nd ref='5'/><nd ref='6'/><tag k='highway' v='residential'/>" + access + "</way></osm>").utf8).write(to: road)
        let source = try await session.importEvidence(at: track)
        let trip = try await session.saveTrip(title: "Gap", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source.id])
        let id = trip.trip.id, analysis = try await session.analyzeTrip(tripID: id)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 5 })
        let dataset = try await session.importNetwork(at: road, origin: .synthetic)
        let original = try await session.proposeRoadRoute(tripID: id, movementID: movement.id, datasetID: dataset.id, mode: .driving,
            maximumSnapDistance: 30)
        let day = try #require(TripRecallDay.days(for: trip.trip).first { $0.contains(movement.start) })
        let preview = try #require(try await session.previewDayRetainedRoadAlternatives(tripID: id,
            expectedRevisionID: analysis.tripRevisionID, analysisID: analysis.id, day: day))
        #expect(preview.records.first { $0.id == movement.id }?.canPreviewPartialExtract == true)
        let trial = preview.trial
        let result = try #require(trial.results.first { $0.mode == .driving })
        #expect(result.candidate == nil && result.reason != nil)
        #expect(result.portions.map(\.pointRange) == (privateExit ? [0...1] : [0...1, 3...4]))
        for part in result.portions {
            #expect(part.start == original.points[part.pointRange.lowerBound].timestamp)
            #expect(part.end == original.points[part.pointRange.upperBound].timestamp)
            #expect(part.geometry.count >= 3 && part.meters > 220)
            let ends = result.attachments(for: part)
            #expect(ends.map(\.id) == [original.points[part.pointRange.lowerBound].id, original.points[part.pointRange.upperBound].id])
            #expect(ends.allSatisfy { $0.meters < 1 && $0.point.accuracyMeters == nil })
        }
        await #expect(throws: (any Error).self) { try await session.saveRetainedRoadAlternative(result) }
        #expect(try await session.routingSnapshot().proposals.map(\.id) == [original.id])
    }
}
