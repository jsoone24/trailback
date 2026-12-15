import Foundation
import Testing
@testable import JourneyCore

struct PhotoPlaceRouteEvidenceTests {
    @Test func preCompositeV1IdentitiesRemainExact() throws {
        // Golden IDs from the earlier generated/public native v1 photo workflow, not owner data.
        let digest = "fb069011c29db1ee1208119cc4091df7b423791ea1e7ca3fcd08a787183cb8e9"
        #expect(try PhotoGPSEvidence.stableID("source:\(digest)") == UUID(uuidString:"54CF1540-AB6D-8D50-9500-5A5595962725"))
        #expect(try PhotoGPSEvidence.stableID("point:\(digest):02147147-8F15-45BB-85B4-0F1EB59127E8") == UUID(uuidString:"5ADD16D1-BE11-8FF8-A05B-10A30800CE3A"))
    }
    @Test func missingPhotoTimeStaysUnknownUntilExplicitClockCorrectionAndHistoryIsRetained() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture,"A.jpg",coordinate:nil)
        _ = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:10:00",offset:nil,coordinate:nil)
        let (library,trip) = try await helper.trip(fixture)
        let photos = try await library.snapshot().photos
        for photo in photos {
            let point = try GeoCoordinate(latitude:photo.filename == "A.jpg" ? 0 : 0.001,longitude:0.002)
            _ = try await library.setPhotoPlaceAnchor(photoID:photo.id,expectedRevisionID:nil,placeName:"Generated pin",coordinate:point,radiusMeters:50,reason:"Generated human record")
        }
        let old = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        let before = try await library.tripWorkspace(tripID:trip.trip.id)
        #expect(before.observations.count == 1 && before.observations.allSatisfy { $0.origin == .humanPhotoPlace })
        let unknown = try #require(photos.first { $0.filename == "B.jpg" })
        _ = try await library.correctClock(photoIDs:[unknown.id],parameters:ClockParameters(timeZoneID:"UTC"),reason:"Explicit generated timezone")
        #expect(try await library.tripWorkspace(tripID:trip.trip.id).isAnalysisStale)
        _ = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        let after = try await library.tripWorkspace(tripID:trip.trip.id)
        #expect(after.observations.count == 2 && after.observations.allSatisfy { $0.origin == .humanPhotoPlace })
        #expect(try await library.tripWorkspace(tripID:trip.trip.id,analysisID:old.id).observations == before.observations)
        #expect(try await library.snapshot().temporal.points.isEmpty)
    }
    @Test func savedHumanPinReplacesBadEXIFOnlyInExplicitCompositeRouteEvidence() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let a = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        let b = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:10:00",coordinate:(5,5))
        let originals = try [a,b].map { try FileDigest.sha256(of:$0) }
        let (library,trip) = try await helper.trip(fixture)
        let old = try await library.analyzeTrip(tripID:trip.trip.id,includePhotoGPS:true)
        let records = try await library.snapshot().photos
        let target = try #require(records.first { $0.filename == "B.jpg" })
        let corrected = try GeoCoordinate(latitude:0.001,longitude:0.002)
        _ = try await library.setPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:nil,placeName:"Generated corrected place",coordinate:corrected,radiusMeters:50,reason:"Authored correction, not GPS")
        let fresh = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        let workspace = try await library.tripWorkspace(tripID:trip.trip.id)
        #expect(workspace.observations.count == 2)
        #expect(workspace.observations.filter { $0.origin == .photoGPS }.count == 1)
        #expect(workspace.observations.filter { $0.origin == .humanPhotoPlace }.map(\.coordinate) == [corrected])
        #expect(!workspace.observations.contains { $0.coordinate.latitude == 5 })
        #expect(try await library.snapshot().temporal.points.isEmpty)
        #expect(try FlightGeometryBuilder.fromTrack(workspace.observations,maximumGap:1000).segments.isEmpty)
        #expect(try await library.recallMapSnapshot(tripID:trip.trip.id).map.layers.isEmpty)
        let file = fixture.root.appendingPathComponent("Generated.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to:file)
        let dataset = try await library.importNetwork(at:file,origin:.synthetic)
        let movement = try #require(fresh.movements.first)
        let proposal = try await library.proposeRoadRoute(tripID:trip.trip.id,movementID:movement.id,datasetID:dataset.id,mode:.walking,maximumSnapDistance:10)
        #expect(proposal.options.first?.path.geometry.count == 3)
        let option = try #require(proposal.options.first)
        _ = try await library.reviewRoadRoute(proposalID:proposal.id,pathID:option.id,reason:"Generated human-pin routing hypothesis")
        let exported = try await library.exportReviewedRoadRoute(proposalID:proposal.id,to:fixture.root)
        let object = try #require(JSONSerialization.jsonObject(with:Data(contentsOf:exported)) as? [String:Any])
        let feature = try #require((object["features"] as? [[String:Any]])?.first)
        let properties = try #require(feature["properties"] as? [String:Any])
        #expect((properties["observationOrigins"] as? [String])?.contains("humanPhotoPlace") == true)
        let input = try await library.prepareAIPhotoInput(photoID:target.id,tripID:trip.trip.id)
        #expect(input.context.observations.isEmpty)
        #expect(GeotagInterpolator.estimate(at:try #require(workspace.observations.first { $0.origin == .humanPhotoPlace }).timestamp,points:workspace.observations) == nil)

        let historical = try await library.tripWorkspace(tripID:trip.trip.id,analysisID:old.id)
        #expect(historical.observations.contains { $0.coordinate.latitude == 5 && $0.origin == .photoGPS })
        #expect(try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces).id == fresh.id)
        let reopened = try LibrarySession.open(at:fixture.library)
        #expect(try await reopened.tripWorkspace(tripID:trip.trip.id).observations == workspace.observations)
        #expect(try [a,b].map { try FileDigest.sha256(of:$0) } == originals)
    }
    @Test func broadHumanPinCannotDisappearAndPermitRoutingAcrossIt() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        _ = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:05:00",coordinate:(5,5))
        _ = try helper.photo(fixture,"C.jpg",time:"2026:06:14 00:10:00",coordinate:(0.001,0.002))
        let (library,trip) = try await helper.trip(fixture)
        let target = try #require(try await library.snapshot().photos.first { $0.filename == "B.jpg" })
        _ = try await library.setPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:nil,placeName:"Broad generated place",coordinate:GeoCoordinate(latitude:0.01,longitude:0.01),radiusMeters:500,reason:"Area known, exact location unknown")
        let analysis = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        let workspace = try await library.tripWorkspace(tripID:trip.trip.id)
        let pin = try #require(workspace.observations.first { $0.origin == .humanPhotoPlace })
        let others = Set(workspace.observations.filter { $0.origin == .photoGPS }.map(\.id))
        #expect(!analysis.movements.contains { Set($0.pointIDs) == others })
        #expect(analysis.movements.contains { $0.kind == .gap && $0.pointIDs.contains(pin.id) })
        let plan = try RecallRoadRoutingPlan(workspace:workspace)
        #expect(plan.tasks.isEmpty && plan.unresolvedIntervalCount > 0)
        let file = fixture.root.appendingPathComponent("Generated.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to:file)
        let dataset = try await library.importNetwork(at:file,origin:.synthetic)
        let movement = try #require(analysis.movements.first)
        await #expect(throws:(any Error).self) {
            try await library.proposeRoadRoute(tripID:trip.trip.id,movementID:movement.id,datasetID:dataset.id,mode:.walking)
        }
    }
    @Test func sourceKindCannotHideCompositePhotoIntegrityChecks() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        let (library,trip) = try await helper.trip(fixture)
        let photo = try #require(try await library.snapshot().photos.first)
        _ = try await library.setPhotoPlaceAnchor(photoID:photo.id,expectedRevisionID:nil,placeName:"Generated pin",coordinate:GeoCoordinate(latitude:0,longitude:0.002),radiusMeters:50,reason:"Generated correction")
        let analysis = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        let workspace = try await library.tripWorkspace(tripID:trip.trip.id)
        let source = try #require(workspace.observations.first?.sourceID)
        let db = try Database(url:fixture.library.appendingPathComponent("Archive.sqlite"),create:false)
        let payload = try #require(db.rows("SELECT payload FROM entities WHERE id=?",[.text(source.uuidString)]).first)
        var value = try #require(JSONSerialization.jsonObject(with:payload) as? [String:Any]); value["kind"] = "gpx"
        try db.execute("UPDATE entities SET payload=? WHERE id=?",[.data(JSONSerialization.data(withJSONObject:value)),.text(source.uuidString)])
        await #expect(throws:(any Error).self) { try await library.tripWorkspace(tripID:trip.trip.id) }
        await #expect(throws:(any Error).self) { try await library.tripWorkspace(tripID:trip.trip.id,analysisID:analysis.id) }
    }
    @Test func nameOnlyHumanAssociationKeepsExistingGPSAndLegacyEvidenceMode() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        let (library,trip) = try await helper.trip(fixture)
        let photo = try #require(try await library.snapshot().photos.first)
        let original = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        let label = try await library.setPhotoPlaceAnchor(photoID:photo.id,expectedRevisionID:nil,placeName:"Human name only",coordinate:nil,radiusMeters:nil,reason:"No invented pin")
        let workspace = try await library.tripWorkspace(tripID:trip.trip.id)
        let expectedCoordinate = try GeoCoordinate(latitude:0,longitude:0.001)
        #expect(workspace.photos.first?.coordinate == expectedCoordinate)
        #expect(workspace.photos.first?.locationBasis == .embedded)
        #expect(workspace.photos.first?.manualAnchor?.placeName == "Human name only")
        #expect(workspace.observations.count == 1 && workspace.observations.first?.origin == .photoGPS)
        #expect(!workspace.isAnalysisStale && workspace.analysis?.id == original.id)
        let cleared = try await library.clearPhotoPlaceAnchor(photoID:photo.id,expectedRevisionID:label.id)
        let reopened = try LibrarySession.open(at:fixture.library)
        let after = try await reopened.tripWorkspace(tripID:trip.trip.id)
        #expect(!after.isAnalysisStale && after.photos.first?.manualAnchor == nil && after.photos.first?.coordinate == expectedCoordinate)
        _ = try await reopened.setPhotoPlaceAnchor(photoID:photo.id,expectedRevisionID:cleared.id,placeName:"Moved pin",
            coordinate:GeoCoordinate(latitude:0,longitude:0.003),radiusMeters:nil,reason:"A different location")
        #expect(try await reopened.tripWorkspace(tripID:trip.trip.id).isAnalysisStale)
    }
    /// The trip's photo bundle worked out on a helper thread while the session reads on gives the
    /// workspace the plain order gives: with no photo source, a GPS bundle, a bundle with a pin, and a
    /// bundle that is no longer the trip's own.
    @Test func workspaceWithPhotoBundleWorkedOutAheadEqualsPlainOrder() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        _ = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:10:00",coordinate:(0,0.002))
        _ = try helper.photo(fixture,"C.jpg",time:"2026:06:14 00:20:00",coordinate:(5,5))
        let (library,trip) = try await helper.trip(fixture)
        let id = trip.trip.id
        func check(_ stage: String) async throws -> TripWorkspace {
            let overlapped = try await library.readTripWorkspace(tripID:id,analysisID:nil,overlapping:true)
            let plain = try await library.readTripWorkspace(tripID:id,analysisID:nil,overlapping:false)
            #expect(overlapped == plain, "\(stage)")
            #expect(try await library.tripWorkspace(tripID:id) == plain, "\(stage)")
            return plain
        }
        #expect(try await check("no photo source").observations.isEmpty)
        _ = try await library.analyzeTrip(tripID:id,includePhotoGPS:true)
        #expect(try await check("GPS bundle").observations.contains { $0.origin == .photoGPS })
        let records = try await library.snapshot().photos
        let target = try #require(records.first { $0.filename == "C.jpg" })
        let pin = try await library.setPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:nil,placeName:"Generated place",
            coordinate:GeoCoordinate(latitude:0,longitude:0.003),radiusMeters:50,reason:"Generated correction")
        _ = try await library.analyzeTrip(tripID:id,photoEvidence:.exifGPSAndHumanPlaces)
        let pinned = try await check("bundle with a pin")
        #expect(pinned.observations.contains { $0.origin == .humanPhotoPlace } && !pinned.isAnalysisStale)
        _ = try await library.setPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:pin.id,placeName:"Moved place",
            coordinate:GeoCoordinate(latitude:0,longitude:0.004),radiusMeters:50,reason:"A different location")
        #expect(try await check("bundle no longer current").isAnalysisStale)
    }
    /// The photo moments and their neighbours built in parts on several threads give the workspace one
    /// photo at a time gives, and the first photo in order whose clock cannot be read is the one whose
    /// error is thrown.
    @Test func workspaceWithPhotoMomentsInPartsEqualsOnePhotoAtATime() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        for step in 0..<9 {
            _ = try helper.photo(fixture,"P\(step).jpg",time:"2026:06:14 00:\(10 + step):00",coordinate:step == 4 ? nil : (0,0.001 * Double(step % 3)))
        }
        let (library,trip) = try await helper.trip(fixture)
        let id = trip.trip.id
        func check(_ stage: String) async throws -> TripWorkspace {
            let inParts = try await library.readTripWorkspace(tripID:id,analysisID:nil,overlapping:true,width:4,perPart:1)
            let plain = try await library.readTripWorkspace(tripID:id,analysisID:nil,overlapping:false,width:1)
            #expect(inParts == plain, "\(stage)")
            return plain
        }
        #expect(try await check("no photo source").photos.count == 9)
        let analysis = try await library.analyzeTrip(tripID:id,includePhotoGPS:true)
        let routed = try await check("GPS bundle")
        #expect(routed.photoNeighborIDs.count == routed.photos.filter { $0.coordinate != nil }.count && routed.photoNeighborIDs.count >= 4 && routed.photoNeighborIDs.values.contains { !$0.isEmpty })
        let historical = try await library.readTripWorkspace(tripID:id,analysisID:analysis.id,width:4,perPart:1)
        #expect(historical == (try await library.readTripWorkspace(tripID:id,analysisID:analysis.id,width:1)))

        // Two photos whose clocks name no zone: the earlier one's error, in parts as one at a time.
        let photos = try await library.snapshot().photos.filter { Set(trip.trip.photoIDs).contains($0.id) }
        let clocks = [3, 6].enumerated().map { number, index in
            ClockRevision(id:UUID(),photoID:photos[index].id,parameters:ClockParameters(timeZoneID:"Broken/Zone\(number)"),
                createdAt:TripTests.start,reason:"Generated",supersedesID:nil)
        }
        let temporal = TemporalSnapshot(sources:[],points:[],clockRevisions:clocks,locationRevisions:[],intervals:[])
        func failure(width: Int) -> String {
            do { _ = try LibrarySession.tripPhotoMoments(photos,trip:trip.trip,temporal:temporal,width:width,perPart:1); return "none" }
            catch { return String(describing:error) }
        }
        #expect(failure(width:4) == failure(width:1) && failure(width:1).contains("Broken/Zone0"))
        let fine = TemporalSnapshot(sources:[],points:[],clockRevisions:[],locationRevisions:[],intervals:[])
        let together = try LibrarySession.tripPhotoMoments(photos,trip:trip.trip,temporal:fine,width:4,perPart:1)
        let alone = try LibrarySession.tripPhotoMoments(photos,trip:trip.trip,temporal:fine,width:1,perPart:1)
        #expect(together.shown == alone.shown && together.analysis == alone.analysis && alone.shown.count == 9)
    }
}
