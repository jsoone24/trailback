import Foundation
import Testing
@testable import JourneyCore

struct CompressedRoadSourceTests {
    // Single gzip member containing a synthetic, attributed GTFS interchange XML.
    let raw = Data(base64Encoded: "H4sIAAAAAAAC/02PTRLCIAyFr8LkAIXWnVO6Uw+gewdL2jJS6EDqz+0FtdpNMsn38pLUPo4s+jm0eO58GBVJOJz2R1iaiiiYy0zGOwm7hxoniz9oTYsuooSBaIpbzvEjKHzo+RdCUzuvkRktoQRm8waRcvYTwFe0WmghyrXgrp5vvslWmgXsshP/F1UuSPXsmi4x/ZAGgN0kBIxGoyOjbFbw1E8xfdy8ABFLWSz3AAAA")!

    @Test func opensAndExportsExactlyTheRetainedCompressedFileWithoutLosingItsSource() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let url = fixture.root.appendingPathComponent("rail.osm.gz")
        try raw.write(to: url)
        let s = try LibrarySession.create(at: fixture.library, title: "Roads")
        #expect(try NetworkSourceDeclaration.read(at: url)?.format == "GTFS")
        await #expect(throws: LibraryError.self) { try await s.importNetwork(at: url, origin: .openStreetMap) }
        let source = try await s.importNetwork(at: url, origin: .other, attribution: "Fixture")
        let again = try LibrarySession.open(at: fixture.library)
        #expect(try await again.network(datasetID: source.id).ways.count == 1)
        #expect(try await again.rawNetwork(datasetID: source.id) == raw)
        let exported = try await again.exportNetwork(datasetID: source.id, to: fixture.root)
        #expect(exported.lastPathComponent.hasSuffix(".osm.gz"))
        #expect(try Data(contentsOf: exported) == raw)
        #expect(try FileDigest.sha256(of: url) == source.contentDigest)
    }

    @Test func truncatedOrCorruptGzipDoesNotBecomeAnAcceptedMap() throws {
        var corrupt = raw; corrupt[corrupt.count - 8] ^= 1
        for invalid in [Data(raw.dropLast()), corrupt, raw + raw] {
            #expect(throws: LibraryError.self) { _ = try OSMNetworkParser.parse(invalid) }
        }
    }
}
