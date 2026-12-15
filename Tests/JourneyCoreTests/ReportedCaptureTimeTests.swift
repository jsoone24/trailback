import Foundation
import Testing
@testable import JourneyCore

struct ReportedCaptureTimeTests {
    let metadata = PhotoMetadata(capturedAt:nil,timezoneOffset:nil,camera:"Generated",lens:nil,width:1,height:1,orientation:1,latitude:nil,longitude:nil)
    @Test func missingOriginalTimeCanHaveAnExplicitHumanInstantWithoutInventingEXIF() throws {
        let time = TripTests.start.addingTimeInterval(3600)
        let resolution = try CameraClock.resolve(metadata,parameters:ClockParameters(timeZoneID:"Asia/Seoul",reportedCaptureTime:time))
        #expect(resolution.original == nil && resolution.corrected == time)
        #expect(resolution.timeBasis.contains("Human-reported"))
        #expect(try CameraClock.resolve(metadata).corrected == nil)
        #expect(metadata.capturedAt == nil)
    }
    @Test func reportedInstantCannotMixWithClockArithmeticOrInvalidValues() throws {
        for parameters in [ClockParameters(offsetSeconds:1,reportedCaptureTime:TripTests.start),
            ClockParameters(driftPPM:1,anchor:TripTests.start,reportedCaptureTime:TripTests.start),
            ClockParameters(timeZoneID:"Unknown/Generated",reportedCaptureTime:TripTests.start),
            ClockParameters(reportedCaptureTime:Date(timeIntervalSince1970:.infinity)),
            ClockParameters(reportedCaptureTime:Date(timeIntervalSince1970:1e100)),
            ClockParameters(reportedCaptureTime:Date(timeIntervalSince1970:253402300800)),
            ClockParameters(anchor:TripTests.start,reportedCaptureTime:TripTests.start)] {
            #expect(throws:(any Error).self) { try CameraClock.resolve(metadata,parameters:parameters) }
        }
    }
    @Test func aZoneTheAppReadIsNotTheOwnersCorrection() {
        let id = UUID()
        let unzoned = PhotoMetadata(capturedAt:"2026:06:14 10:00:00",timezoneOffset:nil,camera:"Generated",lens:nil,width:1,height:1,orientation:1,latitude:nil,longitude:nil)
        let photo = PhotoRecord(id:id,sourceID:UUID(),relativePath:"Generated.jpg",fingerprint:FileFingerprint(bytes:1,modified:.distantPast),metadata:unzoned,previewIssue:nil,contentDigest:nil)
        let read = ClockRevision(id:UUID(),photoID:id,parameters:ClockParameters(timeZoneID:"Asia/Seoul"),createdAt:TripTests.start,
            reason:LibrarySession.assumedZoneReason + " 촬영 위치의 시간대 아든베일의 시각으로 읽었습니다.",supersedesID:nil)
        let byApp = PhotoCaptureDisplayIndex(photos:[photo],clockRevisions:[read]).value(for:id)
        #expect(byApp?.basis == .clockCorrected && byApp?.correctedByApp == true && byApp?.zoneGuessed == false)
        // The trip's zone, for want of any evidence, is still a guess.
        let guessed = ClockRevision(id:UUID(),photoID:id,parameters:ClockParameters(timeZoneID:"Asia/Seoul"),createdAt:TripTests.start,
            reason:LibrarySession.assumedZoneReason(.tripZone,zone:"Asia/Seoul",at:TripTests.start),supersedesID:nil)
        let byGuess = PhotoCaptureDisplayIndex(photos:[photo],clockRevisions:[guessed]).value(for:id)
        #expect(byGuess?.correctedByApp == true && byGuess?.zoneGuessed == true)
        let owner = ClockRevision(id:UUID(),photoID:id,parameters:ClockParameters(timeZoneID:"Asia/Seoul",offsetSeconds:-3600),createdAt:TripTests.start,
            reason:"Generated owner correction",supersedesID:read.id)
        let byOwner = PhotoCaptureDisplayIndex(photos:[photo],clockRevisions:[read,owner]).value(for:id)
        #expect(byOwner?.basis == .clockCorrected && byOwner?.correctedByApp == false)
        #expect(PhotoCaptureDisplayIndex(photos:[photo],clockRevisions:[]).value(for:id)?.correctedByApp == false)
    }
    /// An index made from the last one reads every photo as a fresh index would: unchanged photos keep
    /// their values, and a photo whose clock or metadata changed is read again.
    @Test func anIndexReusingTheLastOneMatchesAFreshIndex() {
        let ids = (0..<4).map { _ in UUID() }
        func record(_ id: UUID, _ wall: String, offset: String?) -> PhotoRecord {
            PhotoRecord(id:id,sourceID:UUID(),relativePath:"Generated.jpg",fingerprint:FileFingerprint(bytes:1,modified:.distantPast),
                metadata:PhotoMetadata(capturedAt:wall,timezoneOffset:offset,camera:"Generated",lens:nil,width:1,height:1,orientation:1,latitude:nil,longitude:nil),
                previewIssue:nil,contentDigest:nil)
        }
        let photos = [record(ids[0],"2026:06:14 23:30:00",offset:nil), record(ids[1],"2026:06:14 10:00:00",offset:"+09:00"),
                      record(ids[2],"2026:06:15 01:00:00",offset:nil), record(ids[3],"2026:06:15 05:00:00",offset:"+00:00")]
        let zone = ClockRevision(id:UUID(),photoID:ids[0],parameters:ClockParameters(timeZoneID:"Asia/Seoul"),createdAt:TripTests.start,
            reason:"Generated zone",supersedesID:nil)
        let shifted = ClockRevision(id:UUID(),photoID:ids[2],parameters:ClockParameters(timeZoneID:"UTC",offsetSeconds:-7200),createdAt:TripTests.start,
            reason:"Generated shift",supersedesID:nil)
        let first = PhotoCaptureDisplayIndex(photos:photos,clockRevisions:[zone])
        // One clock changed, one photo's metadata changed, one photo left and one revision was added.
        let restored = ClockRevision(id:UUID(),photoID:ids[0],parameters:nil,createdAt:TripTests.start,reason:"Restore",supersedesID:zone.id)
        var next = Array(photos.dropLast())
        next[1] = record(ids[1],"2026:06:16 10:00:00",offset:"+09:00")
        let revisions = [zone, restored, shifted]
        let reused = PhotoCaptureDisplayIndex(photos:next,clockRevisions:revisions,reusing:first)
        let fresh = PhotoCaptureDisplayIndex(photos:next,clockRevisions:revisions)
        for id in ids { #expect(reused.value(for:id) == fresh.value(for:id)) }
        #expect(reused.value(for:ids[3]) == nil && reused.value(for:ids[1])?.dayKey == "2026-06-16")
        #expect(PhotoCaptureDisplayIndex(photos:photos,clockRevisions:[zone],reusing:first).value(for:ids[0]) == first.value(for:ids[0]))
    }
    @Test func legacyClockJSONAndDisplayDatesRemainCompatible() throws {
        let old = Data(#"{"driftPPM":0,"offsetSeconds":120,"repeatedTime":"earlier","timeZoneID":"UTC"}"#.utf8)
        let parameters = try JSONDecoder().decode(ClockParameters.self,from:old)
        #expect(parameters.reportedCaptureTime == nil)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        #expect(try encoder.encode(parameters) == old)
        let id = UUID()
        let photo = PhotoRecord(id:id,sourceID:UUID(),relativePath:"Generated.jpg",fingerprint:FileFingerprint(bytes:1,modified:.distantPast),metadata:metadata,previewIssue:nil,contentDigest:nil)
        let reported = ClockRevision(id:UUID(),photoID:id,parameters:ClockParameters(timeZoneID:"America/New_York",reportedCaptureTime:TripTests.start),createdAt:TripTests.start,reason:"Generated human time",supersedesID:nil)
        let index = PhotoCaptureDisplayIndex(photos:[photo],clockRevisions:[reported])
        #expect(index.value(for:id)?.dayKey == "2026-06-13")
        #expect(index.value(for:id)?.basis == .humanReported)
        let restore = ClockRevision(id:UUID(),photoID:id,parameters:nil,createdAt:TripTests.start,reason:"Restore",supersedesID:reported.id)
        #expect(PhotoCaptureDisplayIndex(photos:[photo],clockRevisions:[reported,restore]).value(for:id)?.dayKey == nil)
    }
    @Test func missingTimePhotoEntersDayAndRoutingOnlyAfterExplicitSaveAndCanRestore() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let originalA = try helper.photo(fixture,"Timed.jpg",coordinate:(0,0.001))
        let originalB = try fixture.photo("Untimed.jpg",includeMetadata:false)
        let hashes = try [originalA,originalB].map { try FileDigest.sha256(of:$0) }
        let (library,trip) = try await helper.trip(fixture)
        let state = try await library.snapshot()
        let target = try #require(state.photos.first { $0.filename == "Untimed.jpg" })
        _ = try await library.setPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:nil,placeName:"Generated remembered place",coordinate:GeoCoordinate(latitude:0.001,longitude:0.002),radiusMeters:50,reason:"Authored public fixture")
        let old = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        #expect(try await library.tripWorkspace(tripID:trip.trip.id).observations.count == 1)
        await #expect(throws:(any Error).self) {
            try await library.correctClock(photoIDs:state.photos.map(\.id),parameters:ClockParameters(reportedCaptureTime:TripTests.start),reason:"Must not give all photos one instant")
        }
        #expect(try await library.snapshot().temporal.clockRevisions.isEmpty)
        let instant = TripTests.start.addingTimeInterval(600)
        _ = try await library.correctClock(photoIDs:[target.id],parameters:ClockParameters(timeZoneID:"UTC",reportedCaptureTime:instant),reason:"Human-supplied generated timestamp")
        #expect(try await library.tripWorkspace(tripID:trip.trip.id).isAnalysisStale)
        let updated = try await library.snapshot()
        let index = PhotoCaptureDisplayIndex(photos:updated.photos,clockRevisions:updated.temporal.clockRevisions)
        #expect(index.value(for:target.id)?.dayKey == "2026-06-14" && index.value(for:target.id)?.basis == .humanReported)
        let analysis = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndHumanPlaces)
        let workspace = try await library.tripWorkspace(tripID:trip.trip.id)
        #expect(workspace.observations.contains { $0.timestamp == instant && $0.origin == .humanPhotoPlace })
        #expect(try await library.tripWorkspace(tripID:trip.trip.id,analysisID:old.id).photos.first { $0.id == target.id }?.time == nil)
        let networkFile = fixture.root.appendingPathComponent("Generated.osm"); try Data(RoutingPersistenceTests.xml.utf8).write(to:networkFile)
        let network = try await library.importNetwork(at:networkFile,origin:.synthetic)
        let movement = try #require(analysis.movements.first)
        #expect(try await library.proposeRoadRoute(tripID:trip.trip.id,movementID:movement.id,datasetID:network.id,mode:.walking).options.first?.path.geometry.count == 3)
        let reopened = try LibrarySession.open(at:fixture.library)
        #expect(try await reopened.snapshot().temporal.clockParameters(for:target.id)?.reportedCaptureTime == instant)
        #expect(try await reopened.snapshot().photos.first { $0.id == target.id }?.metadata.capturedAt == nil)
        _ = try await reopened.correctClock(photoIDs:[target.id],parameters:nil,reason:"Restore original unknown time")
        let restored = try await reopened.snapshot()
        #expect(PhotoCaptureDisplayIndex(photos:restored.photos,clockRevisions:restored.temporal.clockRevisions).value(for:target.id)?.dayKey == nil)
        #expect(try await reopened.tripWorkspace(tripID:trip.trip.id).isAnalysisStale)
        #expect(try [originalA,originalB].map { try FileDigest.sha256(of:$0) } == hashes)
    }
    @Test func pairedFilesWithDifferentHumanTimeOrBasisMustRemainVisible() throws {
        let source = UUID(), rawID = UUID(), jpegID = UUID()
        let shared = PhotoMetadata(capturedAt:"2026:06:14 00:00:00",timezoneOffset:"+00:00",camera:"Generated",lens:nil,width:1,height:1,orientation:1,latitude:nil,longitude:nil)
        let photos = [(rawID,"Pair.raf"),(jpegID,"Pair.jpg")].map { id,path in
            PhotoRecord(id:id,sourceID:source,relativePath:path,fingerprint:FileFingerprint(bytes:1,modified:.distantPast),metadata:shared,previewIssue:nil,contentDigest:nil)
        }
        #expect(PhotoRelationships(photos:photos).representativeID(for:rawID) == jpegID)
        let original = PhotoCaptureDisplayIndex(photos:photos,clockRevisions:[])
        #expect(!original.hasDifferentTimeOrBasis(rawID,jpegID))
        for interval in [0.0,600.0] {
            let revision = ClockRevision(id:UUID(),photoID:rawID,parameters:ClockParameters(timeZoneID:"UTC",reportedCaptureTime:TripTests.start.addingTimeInterval(interval)),createdAt:TripTests.start,reason:"Human record for one file only",supersedesID:nil)
            let index = PhotoCaptureDisplayIndex(photos:photos,clockRevisions:[revision])
            #expect(index.value(for:rawID)?.dayKey == index.value(for:jpegID)?.dayKey)
            #expect(index.hasDifferentTimeOrBasis(rawID,jpegID))
        }
        let differentZones = [
            ClockRevision(id:UUID(),photoID:rawID,parameters:ClockParameters(timeZoneID:"UTC",reportedCaptureTime:TripTests.start.addingTimeInterval(36000)),createdAt:TripTests.start,reason:"10 UTC",supersedesID:nil),
            ClockRevision(id:UUID(),photoID:jpegID,parameters:ClockParameters(timeZoneID:"Asia/Seoul",reportedCaptureTime:TripTests.start.addingTimeInterval(3600)),createdAt:TripTests.start,reason:"10 Seoul",supersedesID:nil)]
        let zones = PhotoCaptureDisplayIndex(photos:photos,clockRevisions:differentZones)
        #expect(zones.value(for:rawID)?.localTimestamp == zones.value(for:jpegID)?.localTimestamp)
        #expect(zones.hasDifferentTimeOrBasis(rawID,jpegID))
    }
    @Test func missingOriginalOffsetDoesNotSplitAnUnchangedLegacyPair() throws {
        let source = UUID(), a = UUID(), b = UUID()
        func photo(_ id:UUID,_ path:String,_ offset:String?) -> PhotoRecord {
            PhotoRecord(id:id,sourceID:source,relativePath:path,fingerprint:FileFingerprint(bytes:1,modified:.distantPast),metadata:PhotoMetadata(capturedAt:"2026:06:14 10:00:00",timezoneOffset:offset,camera:"Generated",lens:nil,width:1,height:1,orientation:1,latitude:nil,longitude:nil),previewIssue:nil,contentDigest:nil)
        }
        let original = [photo(a,"Pair.raf",nil),photo(b,"Pair.jpg","+09:00")]
        #expect(PhotoRelationships(photos:original).representativeID(for:a) == b)
        #expect(!PhotoCaptureDisplayIndex(photos:original,clockRevisions:[]).hasDifferentTimeOrBasis(a,b))
        let contradiction = [photo(a,"Pair.raf","+00:00"),photo(b,"Pair.jpg","+09:00")]
        #expect(PhotoCaptureDisplayIndex(photos:contradiction,clockRevisions:[]).hasDifferentTimeOrBasis(a,b))
    }
}
