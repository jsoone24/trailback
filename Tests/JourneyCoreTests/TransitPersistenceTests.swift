import Foundation
import Testing
@testable import JourneyCore

struct TransitPersistenceTests {
    @Test func retainedFeedReopensAndRejectsTamperingWithoutChangingSources() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let input = fixture.root.appendingPathComponent("Synthetic-GTFS")
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: false)
        for (name, data) in GTFSTests.files { try data.write(to: input.appendingPathComponent(name)) }
        let library = try LibrarySession.create(at: fixture.library, title: "Timetable evidence")
        let source = try await library.importTransit(folder: input, attribution: "Authored synthetic GTFS", licenseURL: nil)
        #expect(try await library.importTransit(folder: input, attribution: "Authored synthetic GTFS").id == source.id)
        #expect(source.stopCount == 3 && source.tripCount == 2)
        #expect(try await library.rawTransitFiles(datasetID: source.id) == GTFSTests.files)
        let day = try GTFSServiceDay("20260614")
        #expect(try await library.transitFeed(datasetID: source.id).scheduledLegs(from: "A", to: "B", day: day).count == 1)
        for (name, data) in GTFSTests.files { #expect(try Data(contentsOf: input.appendingPathComponent(name)) == data) }
        let offline = fixture.root.appendingPathComponent("Offline-GTFS")
        try FileManager.default.moveItem(at: input, to: offline)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.transitDatasets().count == 1)
        #expect(try await reopened.transitFeed(datasetID: source.id).scheduledLegs(from: "A", to: "B", day: day).first?.geometry?.count == 3)
        let database = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        var altered = GTFSTests.files
        altered["agency.txt"] = Data("bad".utf8)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try database.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(try encoder.encode(altered)), .text(source.id.uuidString)])
        await #expect(throws: (any Error).self) { try await library.transitFeed(datasetID: source.id) }
        for (name, data) in GTFSTests.files { #expect(try Data(contentsOf: offline.appendingPathComponent(name)) == data) }
    }
}
