import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
import Testing
@testable import JourneyCore

struct AIPhotoInputTests {
    @Test func derivedImageStripsPrivateMetadataAndInputIdentityTracksCorrections() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let original = try fixture.photo("Private-folder-name.jpg", orientation: 6)
        let digest = try FileDigest.sha256(of: original)
        let library = try LibrarySession.create(at: fixture.library, title: "Visual context")
        _ = try await library.reference(folder: fixture.source)
        let photo = try #require(try await library.snapshot().photos.first)
        let input = try await library.prepareAIPhotoInput(photoID: photo.id)
        let again = try await library.prepareAIPhotoInput(photoID: photo.id)
        #expect(input.fingerprint == again.fingerprint)
        #expect(input.context.imageWidth == 800 && input.context.imageHeight == 1200)
        #expect(input.context.photoID == photo.id && input.context.originalSHA256 == digest)
        let source = try #require(CGImageSourceCreateWithData(input.imageJPEG as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
        #expect(properties[kCGImagePropertyGPSDictionary as String] == nil)
        // Image I/O may generate structural EXIF tags for the new raster, but no original time/camera data.
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        #expect(Set(exif.keys).isSubset(of: ["ColorSpace", "PixelXDimension", "PixelYDimension"]))
        #expect(properties[kCGImagePropertyTIFFDictionary as String] == nil)
        let contextText = String(decoding: try input.context.canonicalData(), as: UTF8.self)
        #expect(!contextText.contains(fixture.root.path) && !contextText.contains(photo.filename))
        #expect(input.context.locationBasis == .embedded)
        _ = try await library.correctClock(photoIDs: [photo.id], parameters: ClockParameters(timeZoneID: nil, offsetSeconds: 90), reason: "Synthetic correction")
        let changed = try await library.prepareAIPhotoInput(photoID: photo.id)
        #expect(changed.fingerprint != input.fingerprint)
        #expect(changed.context.correctedTime == input.context.correctedTime?.addingTimeInterval(90))
        #expect(try FileDigest.sha256(of: original) == digest)
        try Data("Changed source".utf8).write(to: original)
        await #expect(throws: (any Error).self) { try await library.prepareAIPhotoInput(photoID: photo.id) }
    }

    @Test func disconnectedPreviewIsIndependentAndBoundToExactCachedBytes() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let original = try fixture.photo("Offline.jpg", orientation: 6)
        let library = try LibrarySession.create(at: fixture.library, title: "Offline")
        _ = try await library.reference(folder: fixture.source)
        let photo = try #require(try await library.snapshot().photos.first)
        let originalInput = try await library.prepareAIPhotoInput(photoID: photo.id)
        let path = await library.thumbnailURL(photo.id)
        let cached = try Data(contentsOf: path)
        try FileManager.default.removeItem(at: original)
        await #expect(throws: (any Error).self) { try await library.prepareAIPhotoInput(photoID: photo.id) }
        let input = try await library.prepareAIPhotoInput(photoID: photo.id, imageSource: .storedPreview)
        #expect(input.context.storedPreviewSHA256 == AIContentDigest.sha256(cached))
        #expect(input.context.originalSHA256 == originalInput.context.originalSHA256)
        #expect(input.fingerprint != originalInput.fingerprint)
        #expect(max(input.context.imageWidth, input.context.imageHeight) == 640)
        let src = try #require(CGImageSourceCreateWithData(input.imageJPEG as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any])
        #expect(properties[kCGImagePropertyGPSDictionary as String] == nil)
        try await library.assertCurrentAIPhotoInput(input)
        // A replaced preview with different bytes is not the previously analyzed input.
        try (cached + Data([0])).write(to: path)
        await #expect(throws: (any Error).self) { try await library.assertCurrentAIPhotoInput(input) }
        try Data("corrupt".utf8).write(to: path)
        await #expect(throws: AIPhotoError.previewUnavailable) { try await library.prepareAIPhotoInput(photoID: photo.id, imageSource: .storedPreview) }
    }

    @Test func tripContextIsBoundedEvidenceAndNeverClaimsVisitOrRawPath() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try fixture.photo("Camera.jpg")
        _ = try fixture.photo("Neighbor.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Trip context")
        _ = try await library.reference(folder: fixture.source)
        let photos = try await library.snapshot().photos
        let time = try #require(CameraClock.resolve(photos[0].metadata).corrected)
        let trip = try await library.saveTrip(title: "Authored trip", start: time.addingTimeInterval(-60), end: time.addingTimeInterval(60), timeZoneID: "Asia/Seoul", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let input = try await library.prepareAIPhotoInput(photoID: photos[0].id, tripID: trip.trip.id)
        #expect(input.context.trip?.revisionID == trip.id)
        #expect(input.context.nearbyPhotos.count == 1 && input.context.observations.isEmpty)
        #expect(input.context.nearbyPhotos.first?.locationBasis == .embedded)
        _ = try await library.saveTrip(id: trip.trip.id, title: "Revised trip", start: trip.trip.start, end: trip.trip.end, timeZoneID: trip.trip.timeZoneID, photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let revised = try await library.prepareAIPhotoInput(photoID: photos[0].id, tripID: trip.trip.id)
        #expect(revised.fingerprint != input.fingerprint)
    }

    @Test func nearbyEvidenceIsCappedAndRetainsRecordedVersusDerivedBasis() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try fixture.photo("Camera.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Bounded evidence")
        _ = try await library.reference(folder: fixture.source)
        let photo = try #require(try await library.snapshot().photos.first)
        let time = try #require(CameraClock.resolve(photo.metadata).corrected)
        let iso = ISO8601DateFormatter()
        let points = (0..<40).map { "<trkpt lat=\"33.5\" lon=\"151.2\"><time>\(iso.string(from: time.addingTimeInterval(Double($0))))</time></trkpt>" }.joined()
        let file = fixture.root.appendingPathComponent("Private-track-name.gpx")
        try Data("<gpx><trk><trkseg>\(points)</trkseg></trk></gpx>".utf8).write(to: file)
        let source = try await library.importEvidence(at: file)
        let trip = try await library.saveTrip(title: "Bounded trip", start: time.addingTimeInterval(-60), end: time.addingTimeInterval(60), timeZoneID: "Asia/Seoul", photoIDs: [photo.id], evidenceSourceIDs: [source.id])
        let input = try await library.prepareAIPhotoInput(photoID: photo.id, tripID: trip.trip.id)
        #expect(input.context.observations.count == 32)
        #expect(input.context.observations.allSatisfy { $0.origin == .recordedTrack })
        #expect(input.context.observations.map(\.timestamp).max() == time.addingTimeInterval(31))
        #expect(!String(decoding: try input.context.canonicalData(), as: UTF8.self).contains(file.lastPathComponent))
    }
}
