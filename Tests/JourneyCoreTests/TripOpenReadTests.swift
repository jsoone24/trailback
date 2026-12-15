import Foundation
import Testing
@testable import JourneyCore

extension LibrarySession {
    /// Saves a row as it is, without the checks of the app's own writes: a row another version wrote, or a damaged one.
    func insertRawEntityForTesting(id: String, kind: String, payload: Data) throws {
        try database.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)", [.text(id), .text(kind), .data(payload)])
    }
    func dropRoadProposalTripIndexForTesting() throws { try database.execute("DROP INDEX IF EXISTS entities_road_proposal_trip") }
    var hasRoadProposalTripIndexForTesting: Bool { database.hasRoadProposalTripIndex }
    func lastRoadProposalRowIDForTesting() throws -> Int64 { try database.lastRoadProposalRowID() }
    func roadReviewsForTesting() throws -> [RoadRouteReview] { try database.entities("roadReview", as: RoadRouteReview.self) }
}

/// Opening a trip reads only what that trip needs, and what it reads comes out as before. Synthetic
/// photos, roads and road rows only.
@Suite(.serialized)
struct TripOpenReadTests {
    /// A road row with some of its fields replaced, as JSON.
    static func row(_ proposal: RoadRouteProposal, _ changes: [String: Any?]) throws -> (id: String, payload: Data) {
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(proposal)) as? [String: Any])
        let id = UUID().uuidString
        object["id"] = id
        for (key, value) in changes { object[key] = value ?? NSNull() }
        return (id, try JSONSerialization.data(withJSONObject: object))
    }
    static func moves(_ proposal: RoadRouteProposal, by degrees: Double) throws -> Any {
        let photo = try #require(proposal.points.first)
        let adjustment = RoadPositionAdjustment(observationID: photo.id, recorded: photo.coordinate,
            placed: try GeoCoordinate(latitude: photo.coordinate.latitude + degrees, longitude: photo.coordinate.longitude))
        return try JSONSerialization.jsonObject(with: JSONEncoder().encode([adjustment]))
    }

    /// A trip whose move has road rows of its own analysis, of an earlier analysis of the trip (one a
    /// review names), of another trip, and newer and older ones for the same move and mode.
    static func library(_ f: ArchiveFixture) async throws -> (session: LibrarySession, tripID: UUID, movementID: UUID, analysis: TripAnalysis) {
        let (s, tid, movementID) = try await OwnerRoadGapTests.ownerDrive(f, from: (10.01, 20.01), to: (10.01, 20.21))
        _ = try await OwnerRoadGapTests.area(f, s, "Stubs",
            nodes: [(1, 10.01, 20.01, []), (2, 10.013, 20.01, []), (3, 10.01, 20.21, []), (4, 10.013, 20.21, [])],
            ways: [(10, [("highway", "residential")], [1, 2]), (11, [("highway", "residential")], [3, 4])])
        _ = try await s.proposeOwnerRoad(tripID: tid, movementID: movementID)
        let rows = try await s.roadProposals(for: [movementID])
        let automatic = try #require(rows.first { $0.joinedAreasVersion == RecallRegionalRoadSources.joinedVersion })
        let owner = try #require(rows.last { $0.joinedAreasVersion == RecallRegionalRoadSources.ownerJoinedVersion })
        let analysis = try #require(try await s.tripWorkspace(tripID: tid).analysis)
        var extra: [(id: String, payload: Data)] = []
        // This analysis: an older automatic road that moved a photo, then the owner's road that moved it further.
        extra.append(try row(automatic, ["positionAdjustments": try moves(automatic, by: 0.0001)]))
        extra.append(try row(owner, ["positionAdjustments": try moves(owner, by: 0.0002)]))
        // Another trip's road for the same move (as no library holds, but the whole-library read looks at it).
        extra.append(try row(owner, ["tripID": UUID().uuidString, "analysisID": UUID().uuidString, "positionAdjustments": try moves(owner, by: 0.0009)]))
        // An earlier analysis of this trip, named by a review: read with the trip, but not this analysis's.
        let older = try row(owner, ["analysisID": UUID().uuidString, "positionAdjustments": try moves(owner, by: 0.0007)])
        extra.append(older)
        // A route-first journey slice of this analysis: never the move's own road.
        extra.append(try row(owner, ["requestSignature": RouteFirstRoads.signaturePrefix + "test", "positionAdjustments": try moves(owner, by: 0.0005)]))
        for (id, payload) in extra { try await s.insertRawEntityForTesting(id: id, kind: "roadProposal", payload: payload) }
        let review = RoadRouteReview(id: UUID(), proposalID: try #require(UUID(uuidString: older.id)), pathID: nil, reason: "test", createdAt: Date(), supersedesID: nil)
        try await s.insertRawEntityForTesting(id: review.id.uuidString, kind: "roadReview", payload: JSONEncoder().encode(review))
        await s.releaseOpenTripCaches()
        return (s, tid, movementID, analysis)
    }

    /// The online plan takes the photos the roads moved from the trip's proposals of this analysis read
    /// on opening, not from a look inside every proposal of the library: the moves are the same.
    @Test func theMovesFromTheTripsOwnRoadsAreTheMovesFromTheWholeLibrary() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID, analysis) = try await Self.library(f)
        let workspace = try await s.tripWorkspace(tripID: tid)
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let whole = try await s.roadPositionAdjustments(analysis: analysis, observations: byID, trustedPhotoIDs: [])
        let saved = try await s.routingSnapshot(tripID: tid, analysisID: analysis.id).proposals
        // The trip's read holds the earlier analysis's row the review names, and no other trip's.
        #expect(saved.contains { $0.analysisID != analysis.id } && saved.allSatisfy { $0.tripID == tid })
        let fromTrip = try await s.roadPositionAdjustments(analysis: analysis, observations: byID, trustedPhotoIDs: [], saved: saved)
        #expect(!whole.isEmpty && whole[movementID]?[.driving]?.isEmpty == false)
        #expect(fromTrip == whole)
        // The plan made on opening reads them so without failing.
        let plan = try await s.prepareOnlineRecallRoadRouting(tripID: tid)
        #expect(plan.analysisID == analysis.id)
    }

    /// The trip's rows read through the trip index are the rows a look inside every proposal finds, in the
    /// same order: for the trip's analysis, for none named, for an earlier one, and for the rows saved
    /// after a given row. Rows that are not JSON, that name no trip or no analysis, or that another
    /// trip's review names, are read (or not) as before.
    @Test func theTripIndexReadsTheRowsTheWholeLibraryReadFinds() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, _, analysis) = try await Self.library(f)
        let template = try #require(try await s.routingSnapshot(tripID: tid, analysisID: analysis.id).proposals.first)
        // An earlier analysis of the trip, read before any row that cannot be decoded is saved.
        let earlier = try #require(try await s.routingSnapshot(tripID: tid, analysisID: nil).proposals.first { $0.analysisID != analysis.id }).analysisID
        func object(_ changes: [String: Any?], removing: [String] = []) throws -> (id: String, payload: Data) {
            var (id, payload) = try Self.row(template, changes)
            var object = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
            for key in removing { object.removeValue(forKey: key) }
            payload = try JSONSerialization.data(withJSONObject: object)
            id = object["id"] as? String ?? id
            return (id, payload)
        }
        var named: [String] = []
        func add(_ row: (id: String, payload: Data), named isNamed: Bool) async throws {
            try await s.insertRawEntityForTesting(id: row.id, kind: "roadProposal", payload: row.payload)
            if isNamed { named.append(row.id) }
        }
        let broken = Data("{not json".utf8)
        try await add((UUID().uuidString, broken), named: true)
        try await add((UUID().uuidString, broken), named: false)
        try await add(try object([:], removing: ["tripID"]), named: true)
        try await add(try object([:], removing: ["tripID"]), named: false)
        try await add(try object(["analysisID": nil]), named: false)
        try await add(try object(["analysisID": nil]), named: true)
        try await add(try object(["tripID": UUID().uuidString]), named: true)
        try await add(try object(["tripID": 7]), named: true)
        try await add(try object([:]), named: false)
        for id in named {
            let review = RoadRouteReview(id: UUID(), proposalID: try #require(UUID(uuidString: id)), pathID: nil, reason: "test", createdAt: Date(), supersedesID: nil)
            try await s.insertRawEntityForTesting(id: review.id.uuidString, kind: "roadReview", payload: JSONEncoder().encode(review))
        }
        // A library made before the index gets it, and it is used.
        try await s.dropRoadProposalTripIndexForTesting()
        #expect(try await !s.hasRoadProposalTripIndexForTesting)
        try await s.addRoadProposalTripIndexIfMissing()
        #expect(try await s.hasRoadProposalTripIndexForTesting)
        let reviews = try await s.roadReviewsForTesting()
        let last = try await s.lastRoadProposalRowIDForTesting()
        for analysisID in [analysis.id, nil, earlier, UUID()] as [UUID?] {
            for (after, upTo) in [(nil, nil), (Int64(1), nil), (last - 4, last), (last - 4, nil)] as [(Int64?, Int64?)] {
                let indexed = try await s.roadProposalRows(tripID: tid, analysisID: analysisID, reviews: reviews, after: after, upTo: upTo)
                let whole = try await s.roadProposalRows(tripID: tid, analysisID: analysisID, reviews: reviews, after: after, upTo: upTo, usingIndex: false)
                #expect(indexed == whole)
                if analysisID == analysis.id, after == nil { #expect(whole.count > 5) }
            }
        }
        // Another trip's rows, by the index too.
        let otherTrip = UUID()
        let other = try await s.roadProposalRows(tripID: otherTrip, analysisID: nil, reviews: reviews, after: nil, upTo: nil)
        #expect(other == (try await s.roadProposalRows(tripID: otherTrip, analysisID: nil, reviews: reviews, after: nil, upTo: nil, usingIndex: false)))
        #expect(!other.isEmpty)
    }

    /// Which saved moves still want a road looked for, asked on every open: answered from the trip's own
    /// rows of the analysis, as from the moves' rows among every proposal of the library.
    @Test func theMovesStillWantingARoadAreFoundFromTheTripsOwnRows() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (s, tid, movementID) = try await OwnerRoadGapTests.ownerDrive(f, from: (10.01, 20.01), to: (10.01, 20.21))
        // Before any road is looked for, the owner's move wants one; read either way.
        #expect(try await s.movesMissingOwnerRoad(tripID: tid) == [movementID])
        #expect(try await s.movesMissingOwnerRoad(tripID: tid, readingWholeLibrary: true) == [movementID])
        // With roads of this analysis, an earlier one's, another trip's and a journey slice saved.
        let g = try ArchiveFixture(); defer { g.clean() }
        let (t, trip, _, _) = try await Self.library(g)
        for build in ["test-build", "other-build"] {
            #expect(try await t.movesMissingOwnerRoad(tripID: trip) == (try await t.movesMissingOwnerRoad(tripID: trip, readingWholeLibrary: true)))
            #expect(try await t.movesWantingWiderGround(tripID: trip, build: build)
                == (try await t.movesWantingWiderGround(tripID: trip, build: build, readingWholeLibrary: true)))
        }
        let analysis = try #require(try await t.tripWorkspace(tripID: trip).analysis)
        let moves = Set(analysis.movements.map(\.id))
        let own = try await t.tripRoadProposals(tripID: trip, analysisID: analysis.id, movements: moves)
        let whole = try await t.tripRoadProposals(tripID: trip, analysisID: analysis.id, movements: moves, readingWholeLibrary: true)
        #expect(!own.isEmpty && own == whole)
    }
}
