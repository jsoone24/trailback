import Foundation
import Testing
@testable import JourneyCore

struct PhotoSimilarityPreparationTests {
    func setup(_ fixture: ArchiveFixture) async throws -> (LibrarySession, PhotoRecord, PhotoRecord) {
        _ = try fixture.photo("Target-undated.jpg",includeMetadata:false)
        _ = try fixture.photo("Reference.jpg")
        let library = try LibrarySession.create(at:fixture.library,title:"Synthetic similarity preparation")
        _ = try await library.reference(folder:fixture.source,minimumAge:0)
        let photos = try await library.snapshot().photos
        return (library,try #require(photos.first{$0.filename == "Target-undated.jpg"}),try #require(photos.first{$0.filename == "Reference.jpg"}))
    }
    func enable(_ library: LibrarySession, policy: AIPrivacyPolicy = .local) async throws {
        _ = try await library.setAIFeaturePolicy(feature:.photoSimilarity,policy:policy,providerID:"apple-vision",model:"VNGenerateImageFeaturePrintRequest",maximumOperationMicros:0,reason:"Synthetic local-neighbor policy")
    }
    @Test func anotherFeaturePermissionCannotPrepareSimilarityAndOffHasNoDispatch() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library,target,reference) = try await setup(fixture)
        _ = try await library.setAIFeaturePolicy(feature:.ocr,policy:.local,providerID:"apple-vision",model:"VNRecognizeTextRequest",maximumOperationMicros:0,reason:"Synthetic OCR permission only")
        await #expect(throws:AILedgerError.unconfigured) { try await library.preparePhotoSimilarity(photoID:target.id,referenceIDs:[reference.id],timeZoneID:"UTC") }
        try await enable(library,policy:.off)
        let before = try await library.snapshot()
        await #expect(throws:AIPrivacyError.disabled) { try await library.preparePhotoSimilarity(photoID:target.id,referenceIDs:[reference.id],timeZoneID:"UTC") }
        let ledger = try await library.aiLedgerSnapshot()
        #expect(ledger.reservations.isEmpty && ledger.claims.isEmpty && ledger.settlements.isEmpty)
        #expect(try await library.snapshot().photos == before.photos)
    }
    @Test(.enabled(if: EngineAvailability.photoFeatures)) func preparationBindsActualCorrectedTimeAndManualLocationWithoutExecutingOrWritingMetadata() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library,target,reference) = try await setup(fixture)
        try await enable(library)
        let instant = Date(timeIntervalSince1970:1_800_000_000)
        _ = try await library.correctClock(photoIDs:[reference.id],parameters:ClockParameters(timeZoneID:"UTC",reportedCaptureTime:instant),reason:"Synthetic clock")
        let coordinate = try GeoCoordinate(latitude:0,longitude:0)
        let location = try await library.setPhotoPlaceAnchor(photoID:reference.id,expectedRevisionID:nil,placeName:"합성 사용자 장소",coordinate:coordinate,radiusMeters:50,reason:"Synthetic user association")
        let before = try await library.snapshot(), input = try await library.preparePhotoSimilarity(photoID:target.id,referenceIDs:[reference.id],timeZoneID:"UTC")
        let source = try #require(input.scope.references.first)
        #expect(source.correctedTime == instant && source.timeBasis == .humanReported)
        #expect(source.coordinate == coordinate && source.locationBasis == .humanAnchor && source.locationRevisionID == location.id)
        #expect(source.placeName == "합성 사용자 장소")
        #expect(input.scope.target.correctedTime == nil && input.scope.target.coordinate == nil)
        #expect(input.request.contextSHA256 == AIContentDigest.sha256(try input.scope.canonicalData()))
        #expect(input.request.feature == .photoSimilarity && input.request.location == .onDevice)
        #expect(try await library.snapshot().photos == before.photos)
        let ledger = try await library.aiLedgerSnapshot()
        #expect(ledger.reservations.isEmpty && ledger.claims.isEmpty)
    }
    @Test(.enabled(if: EngineAvailability.photoFeatures)) func offlineOriginalsStayUnreadAndMissingOrSymlinkCachesHaveAnExplicitScope() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library,target,reference) = try await setup(fixture)
        try await enable(library)
        let offline = fixture.root.appendingPathComponent("Offline-originals")
        try FileManager.default.moveItem(at:fixture.source,to:offline)
        let input = try await library.preparePhotoSimilarity(photoID:target.id,referenceIDs:[reference.id],timeZoneID:"UTC")
        #expect(input.scope.references.map(\.id) == [reference.id])
        let cache = await library.thumbnailURL(reference.id), bytes = try Data(contentsOf:cache)
        try FileManager.default.removeItem(at:cache)
        let outside = fixture.root.appendingPathComponent("Outside-cache.jpg");try bytes.write(to:outside)
        try FileManager.default.createSymbolicLink(at:cache,withDestinationURL:outside)
        let unavailable = try await library.preparePhotoSimilarity(photoID:target.id,referenceIDs:[reference.id],timeZoneID:"UTC")
        #expect(unavailable.scope.references.isEmpty && unavailable.scope.unavailablePhotoIDs == [reference.id])
        #expect(try Data(contentsOf:outside) == bytes)
        let targetCache = await library.thumbnailURL(target.id)
        try FileManager.default.removeItem(at:targetCache)
        await #expect(throws:AIPhotoError.invalidContext) { try await library.preparePhotoSimilarity(photoID:target.id,referenceIDs:[reference.id],timeZoneID:"UTC") }
    }
    @Test(.enabled(if: EngineAvailability.photoFeatures)) func invalidScopeAndCancelledPreparationCreateNoJobOrReceipt() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library,target,reference) = try await setup(fixture)
        try await enable(library)
        await #expect(throws:AIPhotoError.invalidContext) { try await library.preparePhotoSimilarity(photoID:target.id,referenceIDs:[target.id],timeZoneID:"UTC") }
        await #expect(throws:AIPhotoError.staleInput) { try await library.preparePhotoSimilarity(photoID:target.id,referenceIDs:[UUID()],timeZoneID:"UTC") }
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.preparePhotoSimilarity(photoID:target.id,referenceIDs:[reference.id],timeZoneID:"UTC")
        }
        await #expect(throws:CancellationError.self) { try await operation.value }
        #expect(try await library.aiLedgerSnapshot().reservations.isEmpty)
    }
}
