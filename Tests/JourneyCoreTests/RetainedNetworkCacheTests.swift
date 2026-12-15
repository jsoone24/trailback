import Foundation
import Testing
@testable import JourneyCore

struct RetainedNetworkCacheTests {
    private struct Guess: Encodable { let datasetID: UUID; let movementID: UUID }
    private struct Saved: Encodable { let datasetID: UUID; let reason: String }
    private static func xml(_ offset: Int) -> String {
        "<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.002'/><node id='3' lat='0.002' lon='0.002'/><node id='\(4 + offset)' lat='0.004' lon='0.002'/><way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><nd ref='\(4 + offset)'/><tag k='highway' v='residential'/></way></osm>"
    }
    private func library(_ f: ArchiveFixture) async throws -> (LibrarySession, auto: NetworkDataset, other: NetworkDataset, Database) {
        let s = try LibrarySession.create(at: f.library, title: "Retained areas")
        let automatic = f.root.appendingPathComponent("\(LibrarySession.autoStreetsTitle) · 0,0,0.01,0.01.osm")
        let mine = f.root.appendingPathComponent("Mine.osm")
        try Data(Self.xml(0).utf8).write(to: automatic)
        try Data(Self.xml(1).utf8).write(to: mine)
        let a = try await s.importNetwork(at: automatic, origin: .openStreetMap)
        let b = try await s.importNetwork(at: mine, origin: .openStreetMap)
        return (s, a, b, try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false))
    }

    @Test func listsSizesAndRemovesOnlyAutomaticAreasWithTheirUnreviewedGuesses() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, automatic, mine, db) = try await library(f)
        let listed = try await s.retainedNetworkSummaries()
        #expect(listed.count == 2)
        #expect(listed.first { $0.id == automatic.id }?.isAutomatic == true)
        #expect(listed.first { $0.id == mine.id }?.isAutomatic == false)
        #expect(listed.first { $0.id == automatic.id }?.bytes == Int64(Data(Self.xml(0).utf8).count))
        let guess = UUID(), kept = UUID()
        try db.insert(Guess(datasetID: automatic.id, movementID: UUID()), id: guess, kind: "roadProposal")
        try db.insert(Guess(datasetID: mine.id, movementID: UUID()), id: kept, kind: "roadProposal")

        await #expect(throws: (any Error).self) { try await s.deleteAutomaticNetwork(datasetID: mine.id) }
        try await s.deleteAutomaticNetwork(datasetID: automatic.id)
        #expect(try await s.networkDatasets().map(\.id) == [mine.id])
        #expect(try db.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(automatic.id.uuidString)]).isEmpty)
        #expect(try db.rows("SELECT id FROM entities WHERE id=?", [.text(guess.uuidString)]).isEmpty)
        #expect(try db.rows("SELECT id FROM entities WHERE id=?", [.text(kept.uuidString)]).count == 1)
        await #expect(throws: (any Error).self) { try await s.network(datasetID: automatic.id) }
    }

    /// Many areas at once: the reviewed one and the saved one stay with their guesses, every other automatic
    /// area goes with its bytes, its guesses and the note that it was fetched, and the imported file stays.
    @Test func removingAllAtOnceKeepsWhatOneAtATimeKeeps() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, first, mine, db) = try await library(f)
        var free = [first]
        for index in 2..<8 {
            let file = f.root.appendingPathComponent("\(LibrarySession.autoStreetsTitle) · 0,\(index),0.01,\(index).01.osm")
            try Data(Self.xml(index).utf8).write(to: file)
            free.append(try await s.importNetwork(at: file, origin: .openStreetMap))
        }
        let reviewed = free.removeLast(), saved = free.removeLast()
        let proposal = UUID(), savedGuess = UUID()
        try db.insert(Guess(datasetID: reviewed.id, movementID: UUID()), id: proposal, kind: "roadProposal")
        let review = RoadRouteReview(id: UUID(), proposalID: proposal, pathID: nil, reason: "owner", createdAt: Date(), supersedesID: nil)
        try db.insert(review, id: review.id, kind: "roadReview")
        try db.insert(Saved(datasetID: saved.id, reason: "stage"), id: UUID(), kind: "recallRoutePartition")
        try db.insert(Guess(datasetID: saved.id, movementID: UUID()), id: savedGuess, kind: "roadProposal")
        var guesses: [UUID] = [], asked: [UUID] = []
        for area in free {
            for _ in 0..<3 { let id = UUID(); guesses.append(id); try db.insert(Guess(datasetID: area.id, movementID: UUID()), id: id, kind: "roadProposal") }
            let id = UUID(); asked.append(id); try db.insert(Saved(datasetID: area.id, reason: "asked"), id: id, kind: "osmAreaRequest")
        }
        let mineGuess = UUID()
        try db.insert(Guess(datasetID: mine.id, movementID: UUID()), id: mineGuess, kind: "roadProposal")

        let done = try await s.deleteAutomaticNetworks()
        #expect(done.deleted == free.count && done.kept == 2)
        #expect(Set(try await s.networkDatasets().map(\.id)) == [mine.id, reviewed.id, saved.id])
        for area in free {
            #expect(try db.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(area.id.uuidString)]).isEmpty)
            await #expect(throws: (any Error).self) { try await s.network(datasetID: area.id) }
        }
        for id in guesses + asked { #expect(try db.rows("SELECT id FROM entities WHERE id=?", [.text(id.uuidString)]).isEmpty) }
        for id in [proposal, savedGuess, mineGuess] { #expect(try db.rows("SELECT id FROM entities WHERE id=?", [.text(id.uuidString)]).count == 1) }
        // The areas that stay can still be read.
        for area in [reviewed, saved, mine] { _ = try await s.network(datasetID: area.id) }
        let sizes = try await s.retainedNetworkSummaries()
        #expect(sizes.count == 3 && sizes.allSatisfy { $0.bytes > 0 })
        // Nothing more to take: a second time removes nothing and says what stayed.
        let again = try await s.deleteAutomaticNetworks()
        #expect(again.deleted == 0 && again.kept == 2)
    }

    /// Removing a record looks up the track points that name it by an index, in a new library and in one
    /// made before the index: opened once more, the older library has it.
    @Test func trackPointsAreLookedUpByTheirSourceWhenARecordIsRemoved() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try LibrarySession.create(at: f.library, title: "Index")
        let url = f.library.appendingPathComponent("Archive.sqlite")
        let has = "SELECT count(*) FROM main.sqlite_schema WHERE type='index' AND name='track_source'"
        do {
            let db = try Database(url: url, create: false)
            #expect(try db.scalar(has) == "1")
            try db.execute("DROP INDEX track_source")
            #expect(try db.scalar(has) == "0")
        }
        let reopened = try Database(url: url, create: false)
        #expect(try reopened.scalar(has) == "1")
        var plan = ""
        try reopened.forEachTextRow("EXPLAIN QUERY PLAN SELECT 1 FROM track_points WHERE source_id='x'") { plan += ($0.last ?? nil) ?? "" }
        #expect(plan.contains("track_source"))
        // A connection that only reads adds nothing.
        try reopened.execute("DROP INDEX track_source")
        let reader = try Database(url: url, create: false, readOnly: true)
        #expect(try reader.scalar(has) == "0")
    }

    @Test func keepsAnAutomaticAreaThatAReviewedRouteOrSavedRecordUses() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, automatic, _, db) = try await library(f)
        let proposal = UUID()
        try db.insert(Guess(datasetID: automatic.id, movementID: UUID()), id: proposal, kind: "roadProposal")
        let review = RoadRouteReview(id: UUID(), proposalID: proposal, pathID: nil, reason: "owner", createdAt: Date(), supersedesID: nil)
        try db.insert(review, id: review.id, kind: "roadReview")
        await #expect(throws: (any Error).self) { try await s.deleteAutomaticNetwork(datasetID: automatic.id) }
        let kept = try await s.deleteAutomaticNetworks()
        #expect(kept.deleted == 0 && kept.kept == 1)
        #expect(try await s.networkDatasets().contains { $0.id == automatic.id })
        #expect(try db.rows("SELECT id FROM entities WHERE id=?", [.text(proposal.uuidString)]).count == 1)

        try db.execute("DELETE FROM entities WHERE kind='roadReview'")
        try db.insert(Saved(datasetID: automatic.id, reason: "stage"), id: UUID(), kind: "recallRoutePartition")
        await #expect(throws: (any Error).self) { try await s.deleteAutomaticNetwork(datasetID: automatic.id) }
        try db.execute("DELETE FROM entities WHERE kind='recallRoutePartition'")
        let removed = try await s.deleteAutomaticNetworks()
        #expect(removed.deleted == 1 && removed.kept == 0)
    }
}
