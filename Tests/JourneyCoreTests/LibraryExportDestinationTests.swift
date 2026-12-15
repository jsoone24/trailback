import Foundation
import Testing
@testable import JourneyCore

struct LibraryExportDestinationTests {
    private func setup(_ fixture: ArchiveFixture, at url: URL? = nil) async throws -> (LibrarySession, PhotoRecord, EvidenceSource, Data) {
        _ = try fixture.photo("Camera.jpg")
        let library = try LibrarySession.create(at: url ?? fixture.library, title: "Synthetic export destination fixture")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photo = try #require(try await library.snapshot().photos.first)
        let bytes = Data(TemporalTests.gpx.utf8), input = fixture.root.appendingPathComponent("Track.gpx")
        try bytes.write(to: input)
        return (library, photo, try await library.importEvidence(at: input), bytes)
    }

    @Test(arguments: ["catalog", "child", "alias", "otherPackage", "otherTrailbackPackage"])
    func exportsCannotCreateUnmanagedFilesInLibraryPackages(kind: String) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, photo, source, bytes) = try await setup(fixture)
        let destination: URL
        switch kind {
        case "child":
            destination = fixture.library.appendingPathComponent("Exports")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        case "alias":
            destination = fixture.root.appendingPathComponent("CatalogAlias")
            try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: fixture.library)
        case "otherPackage", "otherTrailbackPackage":
            let other = fixture.root.appendingPathComponent(kind == "otherPackage" ? "Other.JOURNEYLIBRARY" : "Other.trailback")
            _ = try LibrarySession.create(at: other, title: "Other synthetic package")
            destination = other.appendingPathComponent("Exports")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        default: destination = fixture.library
        }
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: destination.path))
        let original = try FileDigest.sha256(of: fixture.source.appendingPathComponent("Camera.jpg"))
        await #expect(throws: (any Error).self) { try await library.exportSidecar(photoID: photo.id, to: destination) }
        await #expect(throws: (any Error).self) { try await library.exportRawEvidence(sourceID: source.id, to: destination) }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: destination.path)) == before)
        #expect(try FileDigest.sha256(of: fixture.source.appendingPathComponent("Camera.jpg")) == original)
        #expect(try await library.rawEvidence(sourceID: source.id) == bytes)
        #expect(try await library.snapshot().photos == [photo])
    }

    @Test func ordinarySiblingWithLibraryPrefixStillExportsAndNeverOverwrites() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, photo, source, bytes) = try await setup(fixture)
        let destination = fixture.root.appendingPathComponent("Test.journeylibrary-export")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let sidecar = try await library.exportSidecar(photoID: photo.id, to: destination)
        let originalSidecar = try Data(contentsOf: sidecar)
        let raw = try await library.exportRawEvidence(sourceID: source.id, to: destination)
        #expect(try Data(contentsOf: raw) == bytes)
        await #expect(throws: (any Error).self) { try await library.exportSidecar(photoID: photo.id, to: destination) }
        await #expect(throws: (any Error).self) { try await library.exportRawEvidence(sourceID: source.id, to: destination) }
        #expect(try Data(contentsOf: sidecar) == originalSidecar)
        #expect(try Data(contentsOf: raw) == bytes)
    }
    @Test(arguments: [false, true])
    func activeLibraryWithoutPackageExtensionStillRejectsExports(viaAlias: Bool) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let folder = fixture.root.appendingPathComponent("UnextendedCatalog")
        let (library, photo, source, _) = try await setup(fixture, at: folder)
        let destination: URL
        if viaAlias {
            let alias = fixture.root.appendingPathComponent("UnextendedAlias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
            destination = URL(fileURLWithPath: alias.path, isDirectory: true)
        } else { destination = URL(fileURLWithPath: folder.path, isDirectory: true) }
        await #expect(throws: (any Error).self) { try await library.exportSidecar(photoID: photo.id, to: destination) }
        await #expect(throws: (any Error).self) { try await library.exportRawEvidence(sourceID: source.id, to: destination) }
    }

    @Test(arguments: [false, true])
    func cancelledExportLeavesNoOutputAndCanBeRetried(raw: Bool) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, photo, source, bytes) = try await setup(fixture)
        let folder = fixture.root.appendingPathComponent("CancelledExports")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let sentinel = folder.appendingPathComponent("Keep.txt")
        try Data("unrelated retained bytes".utf8).write(to: sentinel)
        let original = try FileDigest.sha256(of: fixture.source.appendingPathComponent("Camera.jpg"))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            if raw { return try await library.exportRawEvidence(sourceID: source.id, to: folder) }
            return try await library.exportSidecar(photoID: photo.id, to: folder)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Keep.txt"])
        let saved: URL
        if raw { saved = try await library.exportRawEvidence(sourceID: source.id, to: folder) }
        else { saved = try await library.exportSidecar(photoID: photo.id, to: folder) }
        let exported = try Data(contentsOf: saved)
        if raw { #expect(exported == bytes) } else { #expect(!exported.isEmpty) }
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "unrelated retained bytes")
        #expect(try FileDigest.sha256(of: fixture.source.appendingPathComponent("Camera.jpg")) == original)
        #expect(try await library.rawEvidence(sourceID: source.id) == bytes)
    }

    @Test func aliasToAnOrdinaryExternalFolderRemainsUsable() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, photo, source, bytes) = try await setup(fixture)
        let folder = fixture.root.appendingPathComponent("OrdinaryExports")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let alias = fixture.root.appendingPathComponent("OrdinaryAlias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        let sidecar = try await library.exportSidecar(photoID: photo.id, to: alias)
        let raw = try await library.exportRawEvidence(sourceID: source.id, to: alias)
        #expect(sidecar.deletingLastPathComponent().path == folder.path)
        #expect(try Data(contentsOf: raw) == bytes)
    }

}
