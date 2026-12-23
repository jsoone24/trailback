import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
import Testing
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
@testable import JourneyCore

struct RAWFormatTests {
#if canImport(ImageIO)
    @Test func everyRAWExtensionIsOneImageIOReadsAsCameraRAW() {
        let readable = (CGImageSourceCopyTypeIdentifiers() as? [String] ?? []).compactMap { UTType($0) }.filter { $0.conforms(to: .rawImage) }
        let tags = Set(readable.flatMap { $0.tags[.filenameExtension] ?? [] }.map { $0.lowercased() })
        #expect(PhotoDecoder.rawExtensions.subtracting(tags).isEmpty, "ImageIO does not read: \(PhotoDecoder.rawExtensions.subtracting(tags).sorted())")
        let common: Set<String> = ["raf", "dng", "cr2", "cr3", "nef", "nrw", "arw", "srf", "sr2", "orf", "rw2", "pef", "srw", "raw", "rwl", "3fr", "iiq", "erf", "mos", "mrw"]
        #expect(common.isSubset(of: PhotoDecoder.rawExtensions))
        #expect(PhotoDecoder.rawExtensions.isSubset(of: PhotoDecoder.supportedExtensions))
    }
#endif

    @Test func nikonAndSonyRAWImportReadTheirFactsAndPairWithTheirJPEG() async throws {
        // Procedural JPEG pixels under RAW names: these exercise import, metadata and pairing, not RAW decoding.
        let f = try ArchiveFixture(); defer { f.clean() }
        let nef = try f.photo("dcim/DSC_0001.NEF", orientation: 6, camera: "Z 6")
        _ = try f.photo("dcim/DSC_0001.JPG", camera: "Z 6")
        _ = try f.photo("dcim/DSC00002.ARW", orientation: 6, camera: "ILCE-7M4")
        _ = try f.photo("dcim/DSC00002.JPG", camera: "ILCE-7M4")
        let copy = f.source.appendingPathComponent("backup/DSC_0001.NEF")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: nef, to: copy)

        let library = try LibrarySession.create(at: f.library, title: "Synthetic RAW")
        let report = try await library.reference(folder: f.source, minimumAge: 0)
        #expect(report.imported == 5 && report.unsupported == 0, "\(report.issues)")
        let snapshot = try await library.snapshot()
        func record(_ path: String) throws -> PhotoRecord { try #require(snapshot.photos.first { $0.relativePath == path }) }

        for (raw, jpeg, camera) in [("dcim/DSC_0001.NEF", "dcim/DSC_0001.JPG", "FUJIFILM Z 6"), ("dcim/DSC00002.ARW", "dcim/DSC00002.JPG", "FUJIFILM ILCE-7M4")] {
            let r = try record(raw), j = try record(jpeg)
            #expect(r.metadata.camera == camera && r.metadata.capturedAt == "2026:06:14 23:15:30")
            #expect(r.metadata.latitude == -33.5 && r.metadata.longitude == 151.2 && r.previewIssue == nil)
            #expect(snapshot.relationships.companionIDs(for: r.id) == [j.id])
            #expect(snapshot.relationships.representativeID(for: r.id) == j.id)
            #expect(snapshot.relationships.duplicateCount(for: r.id) == (raw.hasSuffix("NEF") ? 1 : 0))
        }
        #expect(snapshot.relationships.duplicateIDs(for: try record("dcim/DSC_0001.NEF").id) == [try record("backup/DSC_0001.NEF").id])
        #expect(snapshot.relationships.companionIDs(for: try record("backup/DSC_0001.NEF").id).isEmpty)
    }

    @Test func aCanonRAWWithoutAnOffsetReadsItsClockFromTheJPEGBesideIt() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("dcim/IMG_0001.CR3", includeGPS: false, includeUTCOffset: false, camera: "EOS R6")
        _ = try f.photo("dcim/IMG_0001.JPG", includeGPS: false, camera: "EOS R6")
        let library = try LibrarySession.create(at: f.library, title: "Synthetic CR3")
        _ = try await library.reference(folder: f.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Synthetic trip", start: Date(timeIntervalSince1970: 1781308800),
            end: Date(timeIntervalSince1970: 1781568000), timeZoneID: "Etc/GMT+6", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let choices = try RAWCompanionClock.candidates(photos: photos, trip: trip.trip, revisions: [], changed: [])
        #expect(choices.map(\.raw.filename) == ["IMG_0001.CR3"] && choices.first?.offset == "+09:00")
    }
}
