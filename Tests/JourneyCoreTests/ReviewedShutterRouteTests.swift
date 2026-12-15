import Foundation
import Testing
@testable import JourneyCore

struct ReviewedShutterRouteTests {
    private func scene(_ f: ArchiveFixture, rawLongitude: Double, third: Bool) async throws -> (LibrarySession, TripRevision, RAWCompanionClock) {
        for (name, clock, x) in [("start.jpg","10:00:00",1.0),("stop.RAF","10:01:00",rawLongitude),
                                  ("stop.jpg","10:01:00",1.001),("end.jpg","10:02:00",1.002)] {
            _ = try f.photo(name, includeUTCOffset: !name.hasSuffix("RAF"), wallTime: "2026:06:14 " + clock, longitudeEast: x)
        }
        if third { _ = try f.photo("different.jpg", camera: "Independent", wallTime: "2026:06:14 10:01:00", longitudeEast: 1.02) }
        let s = try LibrarySession.create(at: f.library, title: "Test shutter")
        _ = try await s.reference(folder: f.source, minimumAge: 0)
        let photos = try await s.snapshot().photos
        let t = try await s.saveTrip(title: "Trip", start: Date(timeIntervalSince1970: 1781308800), end: Date(timeIntervalSince1970: 1781568000),
                                     timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let pair = try #require(try RAWCompanionClock.candidates(photos: photos, trip: t.trip, revisions: [], changed: []).first)
        // Save the owner's reviewed pair as the clock revision the archive keeps for it.
        var revision = ClockRevision(id: UUID(), photoID: pair.id, parameters: pair.parameters, createdAt: Date(),
            reason: "Synthetic reviewed pair", supersedesID: pair.rawRevision)
        revision.rawCompanion = RAWClockEvidence(tripID: t.trip.id, referenceID: pair.reference.id,
            rawDigest: try #require(pair.raw.contentDigest), referenceDigest: try #require(pair.reference.contentDigest),
            referencePath: pair.reference.relativePath, offset: pair.offset, wallTime: try #require(pair.raw.metadata.capturedAt))
        try database(f).insert(revision, id: revision.id, kind: "clockRevision")
        return (s,t,pair)
    }

    private func database(_ f: ArchiveFixture) throws -> Database {
        try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
    }

    @Test func reviewedPairKeepsBothPhotosAndOneRoadJourneyAcrossReopenAndUndo() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, t, pair) = try await scene(f, rawLongitude: 1.001006, third: false)
        let a = try await s.analyzeTrip(tripID: t.trip.id, photoEvidence: .exifGPSAndCorrections)
        let merged = try #require(a.reviewedShutterPairs?.first)
        #expect(merged.rawPhotoID == pair.raw.id && merged.referencePhotoID == pair.reference.id)
        #expect(a.photos.count == 4 && a.observationIDs?.count == 4 && a.movements.count == 1)
        let move = try #require(a.movements.first)
        #expect(move.kind == .movement && move.end.timeIntervalSince(move.start) == 120)
        #expect(move.pointIDs.count == 3 && move.pointIDs.contains(merged.referencePointID) && !move.pointIDs.contains(merged.rawPointID))
        let network = f.root.appendingPathComponent("bent.osm")
        let xml = """
        <osm version="0.6"><node id="1" lat="-33.5" lon="1"/><node id="2" lat="-33.4998" lon="1.0005"/><node id="3" lat="-33.5" lon="1.001"/><node id="4" lat="-33.4998" lon="1.0015"/><node id="5" lat="-33.5" lon="1.002"/><way id="11"><nd ref="1"/><nd ref="2"/><nd ref="3"/><nd ref="4"/><nd ref="5"/><tag k="highway" v="footway"/></way></osm>
        """
        try Data(xml.utf8).write(to: network)
        let road = try await s.importNetwork(at: network, origin: .synthetic)
        let proposal = try await s.proposeRoadRoute(tripID: t.trip.id, movementID: move.id, datasetID: road.id, mode: .walking, maximumSnapDistance: 10)
        let geometry = try #require(proposal.options.first?.path.geometry)
        #expect(geometry.count == 5 && geometry[1].latitude == -33.4998 && geometry[3].latitude == -33.4998)
        let reopened = try LibrarySession.open(at: f.library)
        #expect(try await reopened.tripWorkspace(tripID: t.trip.id).isAnalysisStale == false)
        let correction = try #require(try await reopened.snapshot().temporal.clockRevision(for: pair.id))
        let undo = ClockRevision(id: UUID(), photoID: pair.id, parameters: nil, createdAt: Date(), reason: "Synthetic undo", supersedesID: correction.id)
        try database(f).insert(undo, id: undo.id, kind: "clockRevision")
        #expect(try await reopened.tripWorkspace(tripID: t.trip.id).isAnalysisStale)
        let b = try await reopened.analyzeTrip(tripID: t.trip.id, photoEvidence: .exifGPSAndCorrections)
        #expect(b.reviewedShutterPairs == nil && b.observationIDs?.count == 3)
        let old = try await reopened.tripWorkspace(tripID: t.trip.id, analysisID: a.id)
        #expect(old.analysis?.reviewedShutterPairs == [merged] && old.observations.count == 4)
    }

    @Test(arguments: [false, true])
    func conflictingPositionOrThirdSimultaneousObservationStaysUnknown(third: Bool) async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, t, _) = try await scene(f, rawLongitude: third ? 1.001 : 1.0011, third: third)
        let a = try await s.analyzeTrip(tripID: t.trip.id, includePhotoGPS: true)
        #expect(a.reviewedShutterPairs == nil)
        // An unpaired RAW nine metres from its JPEG in the same second is the same stop; a third
        // camera two kilometres away in that second is a conflict no path joins.
        #expect(a.movements.contains { $0.kind == .gap && $0.start == $0.end } == third)
    }
}
