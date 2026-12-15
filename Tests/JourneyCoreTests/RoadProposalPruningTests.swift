import Foundation
import Testing
@testable import JourneyCore

/// Removing the road guesses of older calculations, only when asked to, keeps every analysis, every
/// record the owner made, every guess something names, and the newest two calculations of each trip
/// whole; what the trip screen shows does not change. Synthetic records only.
struct RoadProposalPruningTests {
    private struct Guess: Encodable {
        let id: UUID; let tripID: UUID; let analysisID: UUID; let datasetID: UUID; let movementID: UUID
        var carriedFromProposalID: UUID? = nil
    }

    private static func trip(_ id: UUID, title: String) -> TravelTrip {
        TravelTrip(id: id, title: title, start: Date(timeIntervalSince1970: 1_781_161_600), end: Date(timeIntervalSince1970: 1_781_561_600),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
    }
    private static func analysis(_ id: UUID, revision: UUID) -> TripAnalysis {
        TripAnalysis(id: id, tripRevisionID: revision, inputSignature: "synthetic-\(id.uuidString)", generatedAt: Date(), algorithm: "synthetic",
            visits: [], movements: [], photos: [], warnings: [], observationIDs: nil, providerIntervals: nil)
    }
    /// Every record, in rowid order, with its kind and payload bytes.
    private static func rows(_ db: Database) throws -> [String: Data] {
        var rows: [String: Data] = [:]
        try db.forEachRow("SELECT CAST(rowid AS TEXT) || ' ' || id || ' ' || kind, payload FROM entities") { key, payload in rows[key] = payload }
        return rows
    }
    private static func fileDigests(_ library: URL) throws -> [String: String] {
        var digests: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: library.path) where name.hasSuffix(".sqlite") || name.hasSuffix("-journal") {
            digests[name] = try FileDigest.sha256(of: library.appendingPathComponent(name))
        }
        return digests
    }

    @Test func removesOnlyUnnamedGuessesOfOlderCalculationsAndKeepsEveryOtherRowAsItWas() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Prune")
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let tripID = UUID(), otherTripID = UUID(), dataset = UUID()
        let revision = TripRevision(id: UUID(), trip: Self.trip(tripID, title: "First"), createdAt: Date(), supersedesID: nil)
        let other = TripRevision(id: UUID(), trip: Self.trip(otherTripID, title: "Other"), createdAt: Date(), supersedesID: nil)
        try db.insert(revision, id: revision.id, kind: "tripRevision")
        try db.insert(other, id: other.id, kind: "tripRevision")
        // Four calculations of the trip, one of the other trip, and one whose revision is not there.
        let a = (0..<4).map { _ in UUID() }, b = UUID(), unplaced = UUID()
        for id in a { try db.insert(Self.analysis(id, revision: revision.id), id: id, kind: "tripAnalysis") }
        try db.insert(Self.analysis(b, revision: other.id), id: b, kind: "tripAnalysis")
        try db.insert(Self.analysis(unplaced, revision: UUID()), id: unplaced, kind: "tripAnalysis")
        var guesses: [UUID: [UUID]] = [:]
        var movements: [UUID: [UUID]] = [:]
        for analysis in a + [b, unplaced] {
            for _ in 0..<3 {
                let id = UUID(), movement = UUID()
                try db.insert(Guess(id: id, tripID: tripID, analysisID: analysis, datasetID: dataset, movementID: movement), id: id, kind: "roadProposal")
                guesses[analysis, default: []].append(id); movements[analysis, default: []].append(movement)
            }
        }
        // A guess of the newest calculation carried from one of the oldest: that does not keep the old one.
        let carried = UUID()
        try db.insert(Guess(id: carried, tripID: tripID, analysisID: a[3], datasetID: dataset, movementID: UUID(),
                            carriedFromProposalID: guesses[a[0]]![2]), id: carried, kind: "roadProposal")
        // The owner's mode choices name the oldest calculation (it stays, its guesses need not); a
        // reviewed road names one guess of the second; kept bytes are filed under one guess of the oldest.
        let review = TripReviewRevision(id: UUID(), analysisID: a[0], candidateID: UUID(), decision: .accepted, title: "Visit",
            mode: .unknown, reason: "owner", createdAt: Date(), supersedesID: nil)
        try db.insert(review, id: review.id, kind: "tripReview")
        let route = RoadRouteReview(id: UUID(), proposalID: guesses[a[1]]![0], pathID: nil, reason: "owner", createdAt: Date(), supersedesID: nil)
        try db.insert(route, id: route.id, kind: "roadReview")
        let raw = Data("synthetic".utf8)
        try db.execute("INSERT INTO evidence_raw(source_id,sha256,bytes) VALUES(?,?,?)",
            [.text(guesses[a[0]]![1].uuidString), .text(FileDigest.sha256(raw)), .data(raw)])

        let expected = Set([guesses[a[0]]![0], guesses[a[0]]![2], guesses[a[1]]![1], guesses[a[1]]![2]].map(\.uuidString))
        let before = try Self.rows(db)
        let keptMovements = Set((movements[a[2]]! + movements[a[3]]! + movements[b]!).map(\.uuidString))
        let movementRowsBefore = try db.roadProposalPayloads(movements: keptMovements, ids: [])
        let automaticBefore = try await library.supersededCalculations()

        // A dry run counts and writes nothing.
        let files = try Self.fileDigests(f.library)
        let dry = try await library.pruneRoadProposals(dryRun: true)
        #expect(dry.dryRun && dry.removed == 0 && dry.removable == expected.count && dry.keptNamed == 2 && dry.olderAnalyses == 2)
        #expect(dry.proposalsBefore == 19)
        // The command's dry run opens the library read-only and counts the same.
        #expect(try await LibrarySession.openReadingOnly(at: f.library).pruneRoadProposals(dryRun: true) == dry)
        #expect(try Self.fileDigests(f.library) == files)
        #expect(try Self.rows(db) == before)

        let result = try await library.pruneRoadProposals()
        #expect(result.removed == expected.count && result.removable == expected.count)
        #expect(result.removableBytes == before.filter { expected.contains(String($0.key.split(separator: " ")[1])) }.reduce(0) { $0 + Int64($1.value.count) })
        // Every row left is the same row it was, at the same rowid; only the expected guesses are gone.
        let after = try Self.rows(db)
        #expect(after == before.filter { !expected.contains(String($0.key.split(separator: " ")[1])) })
        #expect(try db.roadProposalPayloads(movements: keptMovements, ids: []) == movementRowsBefore)
        #expect(try db.scalar("SELECT count(*) FROM evidence_raw") == "1")
        // The automatic tidying's own rule found the same before and after the shared steps moved.
        #expect(automaticBefore.analyses.isEmpty && automaticBefore.proposals.isEmpty)

        // Run again, nothing more is removed and nothing changes.
        let filesAfter = try Self.fileDigests(f.library)
        let again = try await library.pruneRoadProposals()
        #expect(again.removed == 0 && again.removable == 0 && !again.vacuumed)
        #expect(try Self.fileDigests(f.library) == filesAfter)
    }

    @Test func theTripScreenShowsTheSameRoutesAfterOlderGuessesGo() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg")
        _ = try h.photo(f, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (library, trip) = try await h.trip(f)
        let tripID = trip.trip.id
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        // Two earlier calculations of the trip, then the one in use.
        let earlier = [UUID(), UUID()]
        for id in earlier { try db.insert(Self.analysis(id, revision: trip.id), id: id, kind: "tripAnalysis") }
        let analysis = try await library.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let area = f.root.appendingPathComponent("Area.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: area)
        let dataset = try await library.importNetwork(at: area, origin: .synthetic)
        let proposal = try await library.proposeRoadRoute(tripID: tripID, movementID: movement.id, datasetID: dataset.id, mode: .walking)
        // The earlier calculations' guesses: the same road guess, made for their own moves.
        var oldGuesses: [UUID] = []
        for id in earlier {
            let guess = UUID()
            try db.execute("""
                INSERT INTO entities(id,kind,payload) SELECT ?1, kind, CAST(json_set(CAST(payload AS TEXT),'$.id',?1,'$.analysisID',?2,'$.movementID',?3) AS BLOB)
                FROM entities WHERE id=?4
                """, [.text(guess.uuidString), .text(id.uuidString), .text(UUID().uuidString), .text(proposal.id.uuidString)])
            oldGuesses.append(guess)
        }
        let shown = try await library.recallPresentation(tripID: tripID).map.map
        #expect(shown.layers.contains { $0.roadMode == .walking })
        let workspace = try await library.tripWorkspace(tripID: tripID)

        let result = try await library.pruneRoadProposals()
        #expect(result.removed == 1)
        #expect(try db.rows("SELECT payload FROM entities WHERE id=?", [.text(oldGuesses[0].uuidString)]).isEmpty)
        #expect(try !db.rows("SELECT payload FROM entities WHERE id=?", [.text(oldGuesses[1].uuidString)]).isEmpty)
        #expect(try !db.rows("SELECT payload FROM entities WHERE id=?", [.text(proposal.id.uuidString)]).isEmpty)

        let reopened = try LibrarySession.open(at: f.library)
        let again = try await reopened.recallPresentation(tripID: tripID).map.map
        #expect(again.layers.map(\.id) == shown.layers.map(\.id))
        #expect(again.layers.map(\.roadMode) == shown.layers.map(\.roadMode))
        #expect(try await reopened.tripWorkspace(tripID: tripID).analysis == workspace.analysis)
    }

    @Test func aRunAfterAStoppedCompactionStillGivesTheRoomBack() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Room")
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        // Guesses removed before a stop, their pages not yet given back.
        let filler = String(repeating: "synthetic ", count: 2_000)
        for _ in 0..<200 {
            try db.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)",
                [.text(UUID().uuidString), .text("roadProposal"), .data(Data("{\"note\":\"\(filler)\"}".utf8))])
        }
        try db.execute("DELETE FROM entities WHERE kind='roadProposal'")
        let result = try await library.pruneRoadProposals()
        #expect(result.removable == 0 && result.removed == 0)
        #expect(result.vacuumed && result.fileBytesAfter < result.fileBytesBefore)
    }
}
