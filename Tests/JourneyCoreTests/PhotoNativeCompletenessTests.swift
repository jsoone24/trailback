import Testing
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
@testable import JourneyCore

struct PhotoNativeCompletenessTests {
    #if canImport(ImageIO)
    @Test(arguments: ["heic", "png", "tiff"])
    #else
    // The test-only image writer off macOS makes JPEG and PNG only.
    @Test(arguments: ["png"])
    #endif
    func pausedNativeExportCannotFreezePartialCatalogIdentity(format: String) async throws {
        for tail in [2, 3] {
            let fixture = try ArchiveFixture(); defer { fixture.clean() }
            let seed = try fixture.photo("seed.jpg")
            let input = try #require(CGImageSourceCreateWithURL(seed as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(input, 0, nil))
            let type: UTType = format == "heic" ? .heic : format == "png" ? .png : .tiff
            let file = fixture.source.appendingPathComponent("exporting.\(format)")
            let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
            try FileManager.default.removeItem(at: seed) // Exclusively generated seed; not an extra import candidate.
            let complete = try Data(contentsOf: file)
            #expect(complete.count > 32)
            try complete.dropLast(tail == 2 ? 2 : complete.count / 3).write(to: file)
            let library = try LibrarySession.create(at: fixture.library, title: "Paused native export")
            let partial = try await library.reference(folder: fixture.source, minimumAge: 0)
            #expect(partial.imported == 0, "\(format) accepted an incomplete generated image")
            #expect(partial.deferred + partial.failed == 1)
            #expect(try await library.snapshot().photos.isEmpty)
            try complete.write(to: file)
            let finished = try await library.reference(folder: fixture.source, minimumAge: 0)
            #expect(finished.imported == 1 && finished.changed == 0 && finished.failed == 0)
            let photo = try #require(try await library.snapshot().photos.first)
            #expect(photo.contentDigest == FileDigest.sha256(complete))
            #expect(await library.thumbnailData(for: photo.id) != nil)
        }
    }
}
