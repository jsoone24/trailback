import Foundation
import Testing
@testable import JourneyCore

struct FerryMapCrossingsTests {
    @Test func automaticMapNeedsIntermediateEvidenceAndKeepsDeparturesSeparate() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let session = try LibrarySession.create(at: f.library, title: "Water")
        let track = f.root.appendingPathComponent("crossings.gpx")
        try Data("""
        <gpx><trk><trkseg>
        <trkpt lat="0" lon="0"><time>2026-06-14T00:00:00Z</time></trkpt>
        <trkpt lat="0.002" lon="0.005"><time>2026-06-14T00:04:00Z</time></trkpt>
        <trkpt lat="0" lon="0.01"><time>2026-06-14T00:10:00Z</time></trkpt>
        <trkpt lat="0" lon="0"><time>2026-06-14T00:20:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """.utf8).write(to: track)
        let evidence = try await session.importEvidence(at: track)
        let trip = try await session.saveTrip(title:"Test",start:TripTests.start,end:TripTests.start.addingTimeInterval(3600),timeZoneID:"UTC",photoIDs:[],evidenceSourceIDs:[evidence.id])
        _ = try await session.analyzeTrip(tripID: trip.trip.id)
        let w = try await session.tripWorkspace(tripID: trip.trip.id), analysis = try #require(w.analysis)
        let file = f.root.appendingPathComponent("geometry.osm")
        let xml = """
        <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0.002" lon="0.005"/><node id="3" lat="0" lon="0.01"/>
        <way id="4"><nd ref="1"/><nd ref="2"/><nd ref="3"/><tag k="route" v="ferry"/><tag k="duration" v="00:10"/></way></osm>
        """
        try Data(xml.utf8).write(to:file)
        let days = try TripRecallDay.days(for:trip.trip)
        func inspect(_ files:[URL]) async throws -> [FerryMapCrossing] {
            try await session.ferryMapCrossings(tripID:trip.trip.id,revisionID:trip.id,analysisID:analysis.id,days:days,referenceFiles:files,excluding:[]).lines
        }
        let db = f.library.appendingPathComponent("Archive.sqlite"), before = try FileDigest.sha256(of:db)
        let lines = try await inspect([file,file]), line = try #require(lines.first)
        let interior = try GeoCoordinate(latitude:0.002, longitude:0.005)
        #expect(lines.count == 1 && line.interiorCount == 1 && line.path.geometry.contains(interior))
        #expect(line.start == TripTests.start && abs(line.end.timeIntervalSince(line.start) - 600) < 0.01)
        #expect(try FileDigest.sha256(of:db) == before)
        try Data(xml.replacingOccurrences(of:"00:10",with:"01:00").utf8).write(to:file)
        #expect(try await inspect([file]).isEmpty)
        try Data(xml.utf8).write(to:file)
        _ = try await session.importNetwork(at:file,origin:.synthetic,includeTransportWays:true)
        #expect(try await inspect([]).map(\.id) == lines.map(\.id))
    }
}
