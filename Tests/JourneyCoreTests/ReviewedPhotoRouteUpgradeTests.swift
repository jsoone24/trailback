import Foundation
import Testing
@testable import JourneyCore

struct ReviewedPhotoRouteUpgradeTests {
    private struct LegacyInput: Encodable {
        let algorithm: String
        let revision: TripRevision
        let points: [TrackObservation]
        let photos: [TripPhotoMoment]
        let intervals: [SemanticInterval]
    }
    private func oldSignature(_ workspace:TripWorkspace) throws -> String {
        let points = workspace.observations
        let algorithm = points.contains(where:{ $0.origin.isPhotoEvidence }) && points.contains(where:{ $0.origin.isTrackEvidence }) ? TripAnalyzer.photoTrackAlgorithm : (points.contains(where:{ $0.origin == .humanPhotoPlace }) ? TripAnalyzer.photoPlaceAlgorithm : TripAnalyzer.algorithm)
        let input = LegacyInput(algorithm:algorithm,revision:workspace.revision,points:points.sorted { $0.id.uuidString < $1.id.uuidString },
            photos:workspace.photos.sorted { $0.photoID.uuidString < $1.photoID.uuidString },intervals:workspace.intervals.sorted { $0.id.uuidString < $1.id.uuidString })
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return FileDigest.sha256(try encoder.encode(input))
    }
    @Test(arguments:[false,true]) func preUpgradePhotoRouteMustRefreshInsteadOfReusingPlausibleWrongEndpoint(_ human:Bool) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let a = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        let b = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:10:00",coordinate:(0,0.002))
        let hashes = try [a,b].map { try FileDigest.sha256(of:$0) }
        let (library,trip) = try await helper.trip(fixture)
        let target = try #require(try await library.snapshot().photos.first { $0.filename == "B.jpg" })
        if human {
            _ = try await library.setPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:nil,placeName:"Generated corrected place",
                coordinate:GeoCoordinate(latitude:0.001,longitude:0.002),radiusMeters:50,reason:"Generated human correction")
        } else {
            let gpx = fixture.root.appendingPathComponent("Correction.gpx")
            try Data("<gpx><trk><trkseg><trkpt lat='0.001' lon='0.002'><time>2026-06-14T00:10:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to:gpx)
            let source = try await library.importEvidence(at:gpx)
            try await library.acceptGeotag(library.proposeGeotag(photoID:target.id,sourceID:source.id))
        }
        let legacyMode = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPS)
        let before = try await library.tripWorkspace(tripID:trip.trip.id)
        #expect(before.photos.contains { $0.locationBasis == (human ? .humanAnchor : .reviewedEstimate) })
        #expect(before.observations.allSatisfy { $0.origin == .photoGPS })
        let osm = fixture.root.appendingPathComponent("Network.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to:osm)
        let dataset = try await library.importNetwork(at:osm,origin:.synthetic)
        let movement = try #require(legacyMode.movements.first)
        let oldRoute = try await library.proposeRoadRoute(tripID:trip.trip.id,movementID:movement.id,datasetID:dataset.id,mode:.walking,maximumSnapDistance:10)
        #expect(oldRoute.options.first?.path.geometry.count == 2)
        let signature = try oldSignature(before)
        let db = try Database(url:fixture.library.appendingPathComponent("Archive.sqlite"),create:false)
        for (id,fields) in [(legacyMode.id,["inputSignature":signature,"algorithm":TripAnalyzer.algorithm]),(oldRoute.id,["analysisSignature":signature])] {
            let raw = try #require(db.rows("SELECT payload FROM entities WHERE id=?",[.text(id.uuidString)]).first)
            var object = try #require(JSONSerialization.jsonObject(with:raw) as? [String:Any])
            for (key,value) in fields { object[key] = value }
            try db.execute("UPDATE entities SET payload=? WHERE id=?",[.data(JSONSerialization.data(withJSONObject:object)),.text(id.uuidString)])
        }
        let reopened = try LibrarySession.open(at:fixture.library)
        #expect(try await reopened.tripWorkspace(tripID:trip.trip.id).isAnalysisStale)
        #expect(try await reopened.recallMapSnapshot(tripID:trip.trip.id,includeRoadCandidates:true).map.layers.allSatisfy { $0.kind != .unreviewedHypothesis && $0.kind != .reviewedHypothesis })
        await #expect(throws:(any Error).self) { try await reopened.proposeRoadRoute(tripID:trip.trip.id,movementID:movement.id,datasetID:dataset.id,mode:.walking,maximumSnapDistance:10) }
        let history = try await reopened.tripWorkspace(tripID:trip.trip.id,analysisID:legacyMode.id)
        #expect(history.isHistorical && history.observations.contains { $0.coordinate == (try? GeoCoordinate(latitude:0,longitude:0.002)) })
        let refreshed = try await reopened.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndCorrections)
        let correctedMovement = try #require(refreshed.movements.first)
        let corrected = try await reopened.proposeRoadRoute(tripID:trip.trip.id,movementID:correctedMovement.id,datasetID:dataset.id,mode:.walking,maximumSnapDistance:10)
        #expect(corrected.options.first?.path.geometry.count == 3)
        #expect(corrected.points.contains { $0.origin == (human ? .humanPhotoPlace : .reviewedPhotoLocation) && $0.coordinate == (try? GeoCoordinate(latitude:0.001,longitude:0.002)) })
        #expect(try await reopened.routingSnapshot().proposals.contains { $0.id == oldRoute.id })
        #expect(try [a,b].map { try FileDigest.sha256(of:$0) } == hashes)
    }
    @Test(arguments:[false,true]) func rawTrackOnlyAnalysisKeepsItsExactPreUpgradeSignature(_ human:Bool) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:10:00",coordinate:(5,5))
        let (library,trip) = try await helper.trip(fixture)
        let photo = try #require(try await library.snapshot().photos.first)
        let file = fixture.root.appendingPathComponent("Raw-track.gpx")
        try Data("<gpx><trk><trkseg><trkpt lat='0' lon='0.001'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0.001' lon='0.002'><time>2026-06-14T00:10:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to:file)
        let source = try await library.importEvidence(at:file)
        if human {
            _ = try await library.setPhotoPlaceAnchor(photoID:photo.id,expectedRevisionID:nil,placeName:"Generated raw-track place",
                coordinate:GeoCoordinate(latitude:0.001,longitude:0.002),radiusMeters:50,reason:"Generated human context with raw track")
        } else { try await library.acceptGeotag(library.proposeGeotag(photoID:photo.id,sourceID:source.id)) }
        let saved = trip.trip
        _ = try await library.saveTrip(id:saved.id,title:saved.title,start:saved.start,end:saved.end,timeZoneID:saved.timeZoneID,photoIDs:saved.photoIDs,evidenceSourceIDs:[source.id])
        let analysis = try await library.analyzeTrip(tripID:saved.id,photoEvidence:.keepLinkedSources)
        let workspace = try await library.tripWorkspace(tripID:saved.id)
        #expect(workspace.photos.contains { $0.locationBasis == (human ? .humanAnchor : .reviewedEstimate) })
        #expect(workspace.observations.allSatisfy { $0.origin.isTrackEvidence })
        let legacySignature = try oldSignature(workspace)
        #expect(analysis.algorithm == TripAnalyzer.algorithm && analysis.inputSignature == legacySignature)
        #expect(!workspace.isAnalysisStale)
        #expect(try await library.analyzeTrip(tripID:saved.id,photoEvidence:.keepLinkedSources).id == analysis.id)
    }

    @Test(arguments:[false,true]) func representedHumanPinsAndNameOnlyAssociationsKeepLegacySignatures(_ usesPin:Bool) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        _ = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:10:00",coordinate:usesPin ? (0,0.002) : nil)
        let (library,trip) = try await helper.trip(fixture)
        let photo = try #require(try await library.snapshot().photos.first { $0.filename == "B.jpg" })
        let label = try await library.setPhotoPlaceAnchor(photoID:photo.id,expectedRevisionID:nil,placeName:"Generated human association",
            coordinate:usesPin ? GeoCoordinate(latitude:0.001,longitude:0.002) : nil,radiusMeters:usesPin ? 50 : nil,reason:"Generated compatibility context")
        if !usesPin {
            // Pre-upgrade name-only records had no association flag and were included in the route input.
            let db = try Database(url:fixture.library.appendingPathComponent("Archive.sqlite"),create:false)
            var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(label)) as? [String:Any])
            legacy.removeValue(forKey:"placeAssociationOnly")
            try db.execute("UPDATE entities SET payload=? WHERE id=?", [.data(JSONSerialization.data(withJSONObject:legacy)), .text(label.id.uuidString)])
        }
        let analysis = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        let workspace = try await library.tripWorkspace(tripID:trip.trip.id)
        let signature = try oldSignature(workspace)
        #expect(analysis.algorithm == (usesPin ? TripAnalyzer.photoPlaceAlgorithm : TripAnalyzer.algorithm))
        #expect(analysis.inputSignature == signature && !workspace.isAnalysisStale)
        #expect(try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndCorrections).id == analysis.id)
    }

}
