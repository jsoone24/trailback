import Testing
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
@testable import JourneyCore

struct PhotoCompletenessTests {
    @Test func aPausedTruncatedExportDoesNotFreezeAPartialCatalogRecord() async throws {
        for tail in [2, 3] {
            let fixture = try ArchiveFixture(); defer { fixture.clean() }
            let file = try fixture.photo("exporting.jpg")
            let complete = try Data(contentsOf: file)
            #expect(complete.count > 1024)
            let removed = tail == 2 ? 2 : complete.count / 3
            try complete.dropLast(removed).write(to: file)
            let source = try #require(CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary))
            #expect(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil) // Metadata alone can survive truncation.
            let library = try LibrarySession.create(at: fixture.library, title: "Paused export")
            let partial = try await library.reference(folder: fixture.source, minimumAge: 0)
            #expect(partial.imported == 0, "source status \(CGImageSourceGetStatus(source).rawValue), image status \(CGImageSourceGetStatusAtIndex(source, 0).rawValue)")
            #expect(partial.deferred == 1 && partial.failed == 0)
            #expect(try await library.snapshot().photos.isEmpty)
            try complete.write(to: file)
            let finished = try await library.reference(folder: fixture.source, minimumAge: 0)
            #expect(finished.imported == 1 && finished.changed == 0 && finished.failed == 0)
            let photo = try #require(try await library.snapshot().photos.first)
            #expect(partial.addedPhotoExamples.isEmpty && finished.addedPhotoExamples == [photo.id])
        #expect(photo.contentDigest == FileDigest.sha256(complete))
            #expect(await library.thumbnailData(for: photo.id) != nil)
        }
    }

    @Test func embeddedThumbnailMarkersDoNotHideAnIncompletePrimaryImage() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let file = try fixture.photo("embedded.jpg")
        let original = try Data(contentsOf: file)
        // An opaque APP2 segment can contain a complete embedded image. Its EOI is not the primary EOI.
        let payload = Data([0xff, 0xd8, 0xff, 0xd9])
        var data = original.prefix(2) + Data([0xff, 0xe2, 0, 6]) + payload + original.dropFirst(2)
        try data.write(to: file)
        #expect(try PhotoDecoder.decode(file).thumbnail != nil)
        data.removeLast(2)
        try data.write(to: file)
        #expect(throws: JPEGCompleteness.ReadError.incomplete) { try PhotoDecoder.decode(file) }
    }

    @Test func incrementalRetryAfterReopenUsesImageTypeRatherThanExtension() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Arrivals")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let sourceID = try #require(try await library.snapshot().sources.first?.id)
        let file = try fixture.photo("exporting.hif") // JPEG bytes under another supported extension.
        let complete = try Data(contentsOf: file)
        try complete.dropLast(2).write(to: file)
        let partial = try await library.importNewFiles(sourceID: sourceID, relativePaths: ["exporting.hif"], minimumAge: 0)
        #expect(partial.deferred == 1 && partial.imported == 0 && partial.failed == 0)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.snapshot().photos.isEmpty)
        try complete.write(to: file)
        let finished = try await reopened.importNewFiles(sourceID: sourceID, relativePaths: ["exporting.hif"], minimumAge: 0)
        #expect(finished.imported == 1 && finished.changed == 0 && finished.failed == 0)
        let photo = try #require(try await reopened.snapshot().photos.first)
        #expect(partial.addedPhotoExamples.isEmpty && finished.addedPhotoExamples == [photo.id])
        #expect(photo.contentDigest == FileDigest.sha256(complete))
        #expect(await reopened.thumbnailData(for: photo.id) != nil)
        let repeated = try await reopened.rescan(sourceID: sourceID, minimumAge: 0)
        #expect(repeated.unchanged == 1 && repeated.imported == 0 && repeated.changed == 0)
        #expect(try await reopened.snapshot().photos.first?.id == photo.id)
    }

    @Test func largeMetadataCrossesReadBoundariesAndTrailingDataIsAllowed() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let file = try fixture.photo("large-metadata.jpg")
        let original = try Data(contentsOf: file)
        var payload = Data(repeating: 0x42, count: 65_533)
        payload.replaceSubrange(40..<44, with: [0xff, 0xd8, 0xff, 0xd9])
        let data = original.prefix(2) + Data([0xff, 0xe2, 0xff, 0xff]) + payload + original.dropFirst(2)
        try data.write(to: file)
        #expect(try PhotoDecoder.decode(file).thumbnail != nil)
        // Motion-photo or vendor application trailers must not be mistaken for missing primary EOI.
        try (data + Data("application trailer".utf8)).write(to: file)
        #expect(try PhotoDecoder.decode(file).thumbnail != nil)
        try data.dropLast(2).write(to: file)
        #expect(throws: JPEGCompleteness.ReadError.incomplete) { try PhotoDecoder.decode(file) }
        try data.prefix(65_536).write(to: file)
        #expect(throws: JPEGCompleteness.ReadError.incomplete) { try JPEGCompleteness.check(file) }
    }
}
