import Foundation
import Testing
@testable import JourneyCore

struct TransportExportSafetyTests {
    enum Kind: String, CaseIterable, Sendable {
        case road, network, transit, flightEvidence, flightRoute, knowledge
    }

    private struct Prepared: Sendable {
        let library: LibrarySession
        let kind: Kind
        let id: UUID
        let raw: Data?
        let originals: [URL: Data]

        func export(to folder: URL) async throws -> URL {
            switch kind {
            case .road: return try await library.exportReviewedRoadRoute(proposalID: id, to: folder)
            case .network: return try await library.exportNetwork(datasetID: id, to: folder)
            case .transit: return try await library.exportReviewedTransitRoute(proposalID: id, to: folder)
            case .flightEvidence: return try await library.exportFlightEvidence(evidenceID: id, to: folder)
            case .flightRoute: return try await library.exportReviewedFlightRoute(proposalID: id, to: folder)
            case .knowledge: return try await library.exportKnowledgeImport(importID: id, to: folder)
            }
        }

        func verifyOriginals() throws {
            for (url, bytes) in originals {
                #expect(try FileDigest.sha256(of: url) == FileDigest.sha256(bytes))
            }
        }
    }

    // Every case first exports successfully to a separate ordinary folder. Rejection tests
    // therefore cannot pass because of a missing review, stale analysis or corrupt input.
    private func baseline(_ prepared: Prepared, fixture: ArchiveFixture) async throws -> Data {
        let folder = fixture.root.appendingPathComponent("Baseline")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let output = try await prepared.export(to: folder)
        let bytes = try Data(contentsOf: output)
        if let raw = prepared.raw {
            #expect(bytes == raw)
        } else {
            let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            #expect(json["type"] as? String == "FeatureCollection")
            let features = try #require(json["features"] as? [[String: Any]])
            #expect(features.count == 1)
            let feature = try #require(features.first)
            let properties = try #require(feature["properties"] as? [String: Any])
            #expect(properties["proposalID"] as? String == prepared.id.uuidString)
            #expect(properties["reviewID"] as? String != nil)
            let geometry = try #require(feature["geometry"] as? [String: Any])
            if prepared.kind == .flightRoute {
                #expect(properties["associationState"] as? String == "inferred")
                #expect(properties["sampleCoordinateState"] as? String == "inferred")
                #expect(properties["geometryKind"] as? String == "greatCircleFallback")
                let parts = try #require(geometry["coordinates"] as? [[[Double]]])
                #expect(parts.count == 2)
                #expect(parts.allSatisfy { part in zip(part, part.dropFirst()).allSatisfy { abs($0[0] - $1[0]) <= 180 } })
            } else {
                #expect(properties["evidenceState"] as? String == "inferred")
                if prepared.kind == .transit {
                    #expect(geometry["type"] as? String == "MultiLineString")
                    let parts = try #require(geometry["coordinates"] as? [[[Double]]])
                    #expect(parts.count == 2 && parts.allSatisfy { $0.count == 3 })
                } else {
                    #expect(geometry["type"] as? String == "LineString")
                    #expect((geometry["coordinates"] as? [[Double]])?.count == 3)
                }
            }
        }
        try prepared.verifyOriginals()
        return bytes
    }

    @Test(arguments: Kind.allCases)
    func cancelledExportLeavesOnlySentinelAndSameDestinationRetrySucceeds(kind: Kind) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let prepared = try await prepare(kind, fixture: fixture)
        let expected = try await baseline(prepared, fixture: fixture)
        let folder = fixture.root.appendingPathComponent("CancelledExports")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let sentinel = folder.appendingPathComponent("Keep.txt"), retained = Data("unrelated retained bytes".utf8)
        try retained.write(to: sentinel)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await prepared.export(to: folder)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Keep.txt"])
        do {
            let output = try await prepared.export(to: folder)
            #expect(try Data(contentsOf: output) == expected)
        } catch { Issue.record("Uncancelled retry failed: \(error)") }
        #expect(try Data(contentsOf: sentinel) == retained)
        try prepared.verifyOriginals()
    }

    @Test(arguments: Kind.allCases, ["catalog", "child", "alias", "otherPackage", "extensionless", "extensionlessAlias"])
    func managedDestinationsRejectWithoutChangingContents(kind: Kind, destination: String) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let catalog = destination.hasPrefix("extensionless") ? fixture.root.appendingPathComponent("UnextendedCatalog") : fixture.library
        let prepared = try await prepare(kind, fixture: fixture, libraryURL: catalog)
        let expected = try await baseline(prepared, fixture: fixture)
        let folder: URL
        switch destination {
        case "child":
            folder = catalog.appendingPathComponent("Exports")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        case "alias", "extensionlessAlias":
            folder = fixture.root.appendingPathComponent("CatalogAlias")
            try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: catalog)
        case "otherPackage":
            let other = fixture.root.appendingPathComponent("Other.JOURNEYLIBRARY")
            _ = try LibrarySession.create(at: other, title: "Other authored package")
            folder = other.appendingPathComponent("Exports")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        default: folder = URL(fileURLWithPath: catalog.path, isDirectory: true)
        }
        let sentinel = folder.appendingPathComponent("Keep.txt")
        try Data("unrelated retained bytes".utf8).write(to: sentinel)
        let before = try contents(of: fixture.root)
        await #expect(throws: (any Error).self) { try await prepared.export(to: folder) }
        #expect(try contents(of: fixture.root) == before)
        let recovery = fixture.root.appendingPathComponent("Recovery")
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: false)
        let output = try await prepared.export(to: recovery)
        #expect(try Data(contentsOf: output) == expected)
        try prepared.verifyOriginals()
    }

    @Test(arguments: Kind.allCases, [false, true])
    func ordinarySiblingAndAliasExportWithoutOverwriting(kind: Kind, viaAlias: Bool) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let prepared = try await prepare(kind, fixture: fixture)
        let expected = try await baseline(prepared, fixture: fixture)
        let folder = fixture.root.appendingPathComponent("Test.journeylibrary-export")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let selected: URL
        if viaAlias {
            selected = fixture.root.appendingPathComponent("OrdinaryAlias")
            try FileManager.default.createSymbolicLink(at: selected, withDestinationURL: folder)
        } else { selected = folder }
        let output = try await prepared.export(to: selected)
        #expect(output.deletingLastPathComponent().path == folder.resolvingSymlinksInPath().path)
        #expect(try Data(contentsOf: output) == expected)
        let before = try contents(of: fixture.root)
        await #expect(throws: (any Error).self) { try await prepared.export(to: selected) }
        #expect(try contents(of: fixture.root) == before)
        try prepared.verifyOriginals()
    }

    private func contents(of root: URL) throws -> [String: String] {
        let enumerator = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey]))
        var result: [String: String] = [:]
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            let key = String(url.path.dropFirst(root.path.count))
            if values.isSymbolicLink == true {
                result[key] = "link:" + (try FileManager.default.destinationOfSymbolicLink(atPath: url.path))
            } else if values.isDirectory == true { result[key] = "directory" }
            else { result[key] = try FileDigest.sha256(of: url) }
        }
        return result
    }

    private func prepare(_ kind: Kind, fixture: ArchiveFixture, libraryURL: URL? = nil) async throws -> Prepared {
        let library = try LibrarySession.create(at: libraryURL ?? fixture.library, title: "Authored export safety fixture")
        var originals: [URL: Data] = [:]
        func input(_ name: String, _ bytes: Data) throws -> URL {
            let url = fixture.root.appendingPathComponent(name)
            try bytes.write(to: url); originals[url] = bytes
            return url
        }
        if kind == .knowledge {
            let bytes = Data("Authored museum\thttps://example.org/museum\r\n".utf8)
            let file = try input("Bookmarks.txt", bytes)
            let record = try await library.importKnowledgeFile(at: file)
            return Prepared(library: library, kind: kind, id: record.id, raw: bytes, originals: originals)
        }
        if kind == .flightEvidence || kind == .flightRoute {
            let trip = try await library.saveTrip(title: "Synthetic flight", start: TripTests.start, end: TripTests.start.addingTimeInterval(7200), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
            _ = try await library.analyzeTrip(tripID: trip.trip.id)
            let bytes = Data("Authored TEST100 ticket, not an actual booking".utf8)
            let file = try input("Ticket.txt", bytes)
            let annotation = FlightEvidenceAnnotation(label: "TEST100", departure: TripTests.start, arrival: TripTests.start.addingTimeInterval(3600), from: try GeoCoordinate(latitude: 0, longitude: 179), to: try GeoCoordinate(latitude: 0, longitude: -179), attribution: "Synthetic document with manually authored coordinates")
            let evidence = try await library.importFlightEvidence(at: file, tripID: trip.trip.id, annotation: annotation)
            if kind == .flightEvidence { return Prepared(library: library, kind: kind, id: evidence.id, raw: bytes, originals: originals) }
            let proposal = try await library.proposeFlightRoute(tripID: trip.trip.id, evidenceID: evidence.id, kind: .greatCircleFallback)
            try #require(proposal.fitsEvidenceBounds)
            _ = try await library.reviewFlightRoute(proposalID: proposal.id, keep: true, reason: "Keep explicitly inferred fixture fallback")
            return Prepared(library: library, kind: kind, id: proposal.id, raw: nil, originals: originals)
        }
        var networkID: UUID?
        if kind == .network || kind == .road {
            let bytes = Data(RoutingPersistenceTests.xml.utf8)
            let file = try input("Network.osm", bytes)
            let dataset = try await library.importNetwork(at: file, origin: .synthetic)
            if kind == .network { return Prepared(library: library, kind: kind, id: dataset.id, raw: bytes, originals: originals) }
            networkID = dataset.id
        }
        let points = kind == .road
            ? [(0.0, 0.001, "00:00:00"), (0.001, 0.002, "00:02:00")]
            : [(0.0, 0.0, "00:00:00"), (0.0, 0.002, "00:10:00"), (0.0, 0.002, "00:15:00"), (0.002, 0.002, "00:25:00")]
        let entries = points.map { "<trkpt lat='\($0.0)' lon='\($0.1)'><time>2026-06-14T\($0.2)Z</time></trkpt>" }.joined()
        let track = try input("Track.gpx", Data("<gpx><trk><trkseg>\(entries)</trkseg></trk></gpx>".utf8))
        let source = try await library.importEvidence(at: track)
        let trip = try await library.saveTrip(title: "Authored transport", start: TripTests.start, end: TripTests.start.addingTimeInterval(1800), timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: [source.id])
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id)
        if let networkID {
            let movement = try #require(analysis.movements.first)
            let proposal = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: movement.id, datasetID: networkID, mode: .walking, maximumSnapDistance: 10)
            let option = try #require(proposal.options.first)
            try #require(option.path.feasibleUnderProfile == true)
            _ = try await library.reviewRoadRoute(proposalID: proposal.id, pathID: option.id, reason: "Authored time-feasible network candidate")
            return Prepared(library: library, kind: kind, id: proposal.id, raw: nil, originals: originals)
        }
        let folder = fixture.root.appendingPathComponent("GTFS")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for (name, bytes) in GTFSTests.files { _ = try input("GTFS/\(name)", bytes) }
        let dataset = try await library.importTransit(folder: folder, attribution: "Authored synthetic feed")
        let proposal = try await library.proposeTransitRoute(tripID: trip.trip.id, datasetID: dataset.id, from: "A", via: "B", to: "C", serviceDay: "20260614")
        let option = try #require(proposal.options.first)
        try #require(option.fitsEndpointConstraints && option.legs.map(\.mode) == [.rail, .bus])
        _ = try await library.reviewTransitRoute(proposalID: proposal.id, optionID: option.id, reason: "Authored schedule with compatible endpoints")
        return Prepared(library: library, kind: kind, id: proposal.id, raw: nil, originals: originals)
    }
}
