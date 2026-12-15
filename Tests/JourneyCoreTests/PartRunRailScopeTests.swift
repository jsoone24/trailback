import Foundation
import Testing
@testable import JourneyCore

/// A recalculation of some days looks for the train rides of those days' moves only. Synthetic moves.
struct PartRunRailScopeTests {
    @Test func onlyTheMovesOverlappingTheAffectedDaysAreLookedAtAgain() {
        let midnight = Date(timeIntervalSince1970: 1_781_395_200)
        let days = (0..<3).map { TripRecallDay(id: "day\($0 + 1)", number: $0 + 1, interval: .init(start: midnight.addingTimeInterval(Double($0) * 86_400), duration: 86_400)) }
        func move(_ startHour: Double, _ endHour: Double) -> MovementCandidate {
            MovementCandidate(id: UUID(), sourceID: UUID(), start: midnight.addingTimeInterval(startHour * 3600),
                end: midnight.addingTimeInterval(endHour * 3600), pointIDs: [UUID(), UUID()], kind: .movement,
                minimumDistanceMeters: nil, modeAlternatives: [.rail], method: "fixture")
        }
        let first = move(9, 10), overnight = move(23, 25), second = move(34, 36), third = move(58, 60)
        let analysis = TripAnalysis(id: UUID(), tripRevisionID: UUID(), inputSignature: "fixture", generatedAt: midnight,
            algorithm: "fixture", visits: [], movements: [first, overnight, second, third], photos: [],
            warnings: [], observationIDs: nil, providerIntervals: nil)
        #expect(LibrarySession.movementIDs(of: analysis, overlapping: [days[1]]) == [overnight.id, second.id])
        // A retime: the day the photo left and the day it reached.
        #expect(LibrarySession.movementIDs(of: analysis, overlapping: [days[0], days[2]]) == [first.id, overnight.id, third.id])
        #expect(LibrarySession.movementIDs(of: analysis, overlapping: []).isEmpty)
    }
}

/// A photo taken out of a trip: the analysis that follows keeps every road whose move is unchanged, on the
/// photo's own day too, and only the moves that lost their road are matched again. Synthetic photos and roads.
struct MembershipRoadCarryTests {
    @Test func takingAPhotoOutKeepsTheDaysOtherRoadsAndLeavesOnlyItsMovesToMatch() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg", coordinate: (0, 0.00002))
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        _ = try helper.photo(fixture, "B2.jpg", time: "2026:06:14 00:45:00", coordinate: (0, 0.002))
        _ = try helper.photo(fixture, "C.jpg", time: "2026:06:14 00:50:00", coordinate: (0.002, 0.002))
        _ = try helper.photo(fixture, "D.jpg", time: "2026:06:14 00:55:00", coordinate: (0, 0.00002))
        let (library, trip) = try await helper.trip(fixture)
        let id = trip.trip.id
        let file = fixture.root.appendingPathComponent("Generated.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: file)
        let dataset = try await library.importNetwork(at: file, origin: .synthetic)
        let old = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections)
        let moves = old.movements.filter { $0.kind == .movement }.sorted { $0.start < $1.start }
        try #require(moves.count == 2 && moves[1].pointIDs.count == 3)
        for move in moves {
            let road = try await library.proposeRoadRoute(tripID: id, movementID: move.id, datasetID: dataset.id, mode: .walking, maximumSnapDistance: 30)
            try #require(road.options.contains { $0.path.feasibleUnderProfile == true })
        }
        let day = try #require(try TripRecallDay.days(for: trip.trip).first)
        // The stay between them (B to B2, a gap of no length) has no road either way.
        let unroutedBefore = try await library.movesWithoutRoad(tripID: id, on: [day])
        #expect(unroutedBefore.isDisjoint(with: moves.map(\.id)))
        // C taken out: A→B stays as it was; B2→C→D becomes B2→D.
        let photos = try await library.snapshot().photos
        let c = try #require(photos.first { $0.filename == "C.jpg" })
        let saved = try await library.saveTrip(id: id, title: trip.trip.title, start: trip.trip.start, end: trip.trip.end,
            timeZoneID: trip.trip.timeZoneID, photoIDs: trip.trip.photoIDs.filter { $0 != c.id }, evidenceSourceIDs: [])
        #expect(!saved.trip.photoIDs.contains(c.id))
        let next = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true)
        let nextMoves = next.movements.filter { $0.kind == .movement }.sorted { $0.start < $1.start }
        try #require(nextMoves.count == 2)
        let routing = try await library.routingSnapshot()
        let carried = routing.proposals.filter { $0.analysisID == next.id && $0.carriedFromProposalID != nil }
        #expect(carried.map(\.movementID) == [nextMoves[0].id])
        #expect(nextMoves[0].start == moves[0].start && nextMoves[0].end == moves[0].end)
        // Only the joined move is left to match, on the day the photo was taken out of.
        let unrouted = try await library.movesWithoutRoad(tripID: id, on: [day])
        #expect(unrouted.contains(nextMoves[1].id) && !unrouted.contains(nextMoves[0].id))
        #expect(unrouted.count == unroutedBefore.count + 1)
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: id, movements: unrouted)
        let planned = Set(plan.assignments.map(\.task.movementID))
        #expect(planned.contains(nextMoves[1].id) && planned.isSubset(of: unrouted))
        // C put back: A→B still keeps its road; B2→C→D is a move again and has none.
        _ = try await library.saveTrip(id: id, title: trip.trip.title, start: trip.trip.start, end: trip.trip.end,
            timeZoneID: trip.trip.timeZoneID, photoIDs: trip.trip.photoIDs, evidenceSourceIDs: [])
        let back = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true)
        let backMoves = back.movements.filter { $0.kind == .movement }.sorted { $0.start < $1.start }
        try #require(backMoves.count == 2 && backMoves[1].pointIDs.count == 3)
        let kept = try await library.routingSnapshot().proposals.filter { $0.analysisID == back.id && $0.carriedFromProposalID != nil }
        #expect(kept.map(\.movementID) == [backMoves[0].id])
        let again = try await library.movesWithoutRoad(tripID: id, on: [day])
        #expect(again.contains(backMoves[1].id) && !again.contains(backMoves[0].id))
    }

    /// A train check over some moves keeps this analysis's other rides and takes away those of older analyses.
    @Test func aRunOverSomeMovesDropsOlderAnalysesRides() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg")
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.02))
        let (library, trip) = try await helper.trip(fixture)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first)
        let geometry = [try GeoCoordinate(latitude: 0, longitude: 0), try GeoCoordinate(latitude: 0, longitude: 0.02)]
        func line(_ analysisID: UUID) -> RecallRailLine {
            RecallRailLine(id: UUID(), tripID: trip.trip.id, analysisID: analysisID, movementID: movement.id,
                start: movement.start, end: movement.end, geometry: geometry, datasetID: UUID(), basis: .nearRailway)
        }
        let older = line(UUID()), current = line(analysis.id)
        try await library.insertRailLineForTesting(older)
        try await library.insertRailLineForTesting(current)
        _ = try await library.inferRecallRailLines(tripID: trip.trip.id, moves: [UUID()])
        #expect(try await library.recallRailLines(tripID: trip.trip.id).map(\.id) == [current.id])
        // The move looked at again loses the ride no railway supports now.
        _ = try await library.inferRecallRailLines(tripID: trip.trip.id, moves: [movement.id])
        #expect(try await library.recallRailLines(tripID: trip.trip.id).isEmpty)
    }
}

private extension LibrarySession {
    func insertRailLineForTesting(_ line: RecallRailLine) throws { try database.insert(line, id: line.id, kind: "recallRailLine") }
}

extension MembershipRoadCarryTests {
    /// A→B, a stay at B, and B2→C→D, each move with a walking road over a synthetic street.
    private func walkedTrip(_ fixture: ArchiveFixture) async throws
        -> (library: LibrarySession, trip: TripRevision, old: TripAnalysis, moves: [MovementCandidate], c: UUID) {
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg", coordinate: (0, 0.00002))
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        _ = try helper.photo(fixture, "B2.jpg", time: "2026:06:14 00:45:00", coordinate: (0, 0.002))
        _ = try helper.photo(fixture, "C.jpg", time: "2026:06:14 00:50:00", coordinate: (0.002, 0.002))
        _ = try helper.photo(fixture, "D.jpg", time: "2026:06:14 00:55:00", coordinate: (0, 0.00002))
        let (library, trip) = try await helper.trip(fixture)
        let file = fixture.root.appendingPathComponent("Generated.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: file)
        let dataset = try await library.importNetwork(at: file, origin: .synthetic)
        let old = try await library.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections)
        let moves = old.movements.filter { $0.kind == .movement }.sorted { $0.start < $1.start }
        try #require(moves.count == 2 && moves[1].pointIDs.count == 3)
        for move in moves {
            let road = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: move.id, datasetID: dataset.id,
                mode: .walking, maximumSnapDistance: 30)
            try #require(road.options.contains { $0.path.feasibleUnderProfile == true })
        }
        let c = try #require(try await library.snapshot().photos.first { $0.filename == "C.jpg" }).id
        return (library, trip, old, moves, c)
    }

    private func save(_ library: LibrarySession, _ trip: TripRevision, without removed: UUID?) async throws {
        _ = try await library.saveTrip(id: trip.trip.id, title: trip.trip.title, start: trip.trip.start, end: trip.trip.end,
            timeZoneID: trip.trip.timeZoneID, photoIDs: trip.trip.photoIDs.filter { $0 != removed }, evidenceSourceIDs: [])
    }

    /// The move the owner gave a mode keeps the road found for that mode when a photo elsewhere is taken
    /// out: its road is not taken off the map to be looked for again, and the owner's search has nothing to do.
    /// So does a move whose mode the owner gave and took back.
    @Test func anUnchangedMoveTheOwnerGaveAModeKeepsItsRoadWhenAPhotoIsTakenOut() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, old, moves, c) = try await walkedTrip(fixture)
        let id = trip.trip.id
        _ = try await library.reviewTripCandidate(tripID: id, analysisID: old.id, candidateID: moves[0].id,
            decision: .accepted, title: "걷기", mode: .walking, reason: "직접 고름")
        let owners = try #require(try await library.proposeOwnerRoad(tripID: id, movementID: moves[0].id))
        try #require(owners.options.contains { $0.path.geometry.count >= 2 })
        #expect(try await library.movesMissingOwnerRoad(tripID: id).isEmpty)
        try await save(library, trip, without: c)
        let next = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true)
        let kept = try #require(next.movements.first { $0.start == moves[0].start && $0.end == moves[0].end })
        let review = try await library.tripReviews().last { $0.analysisID == next.id && $0.candidateID == kept.id }
        #expect(review?.mode == .walking)
        let carried = try await library.routingSnapshot().proposals.filter { $0.analysisID == next.id && $0.movementID == kept.id }
        let road = try #require(carried.first { $0.carriedFromProposalID == owners.id })
        #expect(road.options == owners.options && road.ownerRequestDigest == owners.ownerRequestDigest
            && road.nodeRulesVersion == owners.nodeRulesVersion && road.joinedAreasVersion == owners.joinedAreasVersion)
        #expect(try await library.movesMissingOwnerRoad(tripID: id).isEmpty)
        // The mode taken back: the move is the automatic one again, and its roads still go along.
        _ = try await library.reviewTripCandidate(tripID: id, analysisID: next.id, candidateID: kept.id,
            decision: .unreviewed, title: "자동 선택", mode: .unknown, reason: "자동 선택으로 되돌림")
        try await save(library, trip, without: nil)
        let back = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true)
        let again = try #require(back.movements.first { $0.start == moves[0].start && $0.end == moves[0].end })
        let rows = try await library.routingSnapshot().proposals.filter { $0.analysisID == back.id && $0.movementID == again.id }
        #expect(rows.contains { $0.carriedFromProposalID == road.id })
        #expect(rows.allSatisfy { $0.carriedFromProposalID != nil })
    }

    /// A photo taken out right after another photo's time was edited, before that edit's own pass worked the
    /// trip out again: the analysis that follows still carries the road of every move neither change touched,
    /// from the stale analysis, and the undo can name that analysis too.
    @Test func aPhotoTakenOutWhileTheAnalysisIsStaleStillKeepsTheUntouchedRoads() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, old, moves, c) = try await walkedTrip(fixture)
        let id = trip.trip.id
        let d = try #require(try await library.snapshot().photos.first { $0.filename == "D.jpg" }).id
        _ = try await library.correctClock(photoIDs: [d], parameters: ClockParameters(timeZoneID: nil, offsetSeconds: 60), reason: "Synthetic retime")
        #expect(try await library.tripWorkspace(tripID: id).isAnalysisStale)
        try await save(library, trip, without: c)
        let next = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true)
        let first = try #require(next.movements.first { $0.start == moves[0].start && $0.end == moves[0].end })
        let carried = try await library.routingSnapshot().proposals.filter { $0.analysisID == next.id && $0.carriedFromProposalID != nil }
        #expect(carried.map(\.movementID) == [first.id])
        // Put back, with the roads of the analysis that was stale when the photo was taken out.
        try await save(library, trip, without: nil)
        let back = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true,
            restoringRoadsFrom: old.id)
        let again = try #require(back.movements.first { $0.start == moves[0].start && $0.end == moves[0].end })
        let rows = try await library.routingSnapshot().proposals.filter { $0.analysisID == back.id && $0.movementID == again.id }
        #expect(rows.count == 1 && rows.allSatisfy { $0.carriedFromProposalID != nil })
    }

    /// Undo of a photo taken out: the moves it brings back as they were before get the roads they had
    /// then, from the analysis before the change; a move the analysis in between kept is carried from it once.
    @Test func puttingAPhotoBackGivesItsMovesTheRoadsTheyHadBefore() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, old, moves, c) = try await walkedTrip(fixture)
        let id = trip.trip.id
        let before = try await library.routingSnapshot().proposals.filter { $0.analysisID == old.id }
        let joinedRoad = try #require(before.first { $0.movementID == moves[1].id })
        // The owner named B2→C→D's mode; taking C out joins it, and putting C back splits it again.
        _ = try await library.reviewTripCandidate(tripID: id, analysisID: old.id, candidateID: moves[1].id,
            decision: .accepted, title: "케이블카", mode: .unknown, reason: RecallOtherMode.reason)
        try await save(library, trip, without: c)
        let next = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true)
        let day = try #require(try TripRecallDay.days(for: trip.trip).first)
        try await save(library, trip, without: nil)
        let back = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true,
            restoringRoadsFrom: old.id)
        #expect(back.id != next.id)
        let backMoves = back.movements.filter { $0.kind == .movement }.sorted { $0.start < $1.start }
        try #require(backMoves.count == 2 && backMoves[1].pointIDs.count == 3)
        let rows = try await library.routingSnapshot().proposals.filter { $0.analysisID == back.id }
        // B2→C→D is drawn as before C was taken out, without waiting for a pass to match it again.
        let restored = try #require(rows.first { $0.movementID == backMoves[1].id })
        #expect(restored.carriedFromProposalID == joinedRoad.id && restored.options == joinedRoad.options)
        // A→B, kept by the analysis in between, is carried from it alone.
        let first = rows.filter { $0.movementID == backMoves[0].id }
        let between = try await library.routingSnapshot().proposals.filter { $0.analysisID == next.id }.map(\.id)
        #expect(first.count == 1 && first.allSatisfy { $0.carriedFromProposalID.map(between.contains) == true })
        #expect(try await library.movesWithoutRoad(tripID: id, on: [day]).isDisjoint(with: backMoves.map(\.id)))
        // The owner's choice comes back with it.
        let modes = try await library.acceptedRecallMovementModes(workspace: library.tripWorkspace(tripID: id))
        #expect(modes[backMoves[1].id] == .unknown)
    }

    /// A mode chosen while a photo taken out is being worked out (the trip saved, its analysis stale) or
    /// after the new analysis stands, on the move the screen still showed: it is kept on that move, and
    /// the same move of the new analysis has it too, once, whichever came first.
    @Test func aModeChosenWhileAPhotoIsTakenOutFollowsTheMoveIntoTheNewAnalysis() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, old, moves, c) = try await walkedTrip(fixture)
        let id = trip.trip.id
        try await save(library, trip, without: c)
        // Stale: nothing to write it on yet, so no move is given back.
        let during = try await library.reviewTripMove(tripID: id, analysisID: old.id, movementID: moves[0].id,
            decision: .accepted, title: "걷기", mode: .walking, reason: "직접 고름")
        #expect(during == nil)
        let next = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true)
        let kept = try #require(next.movements.first { $0.start == moves[0].start && $0.end == moves[0].end })
        #expect(try await library.carryTripMoveReview(tripID: id, analysisID: old.id, movementID: moves[0].id) == kept.id)
        var reviews = try await library.tripReviews().filter { $0.analysisID == next.id && $0.candidateID == kept.id }
        #expect(reviews.count == 1 && reviews.last?.mode == .walking)
        // After it stands: written on the old move and on the new one at once.
        let after = try await library.reviewTripMove(tripID: id, analysisID: old.id, movementID: moves[0].id,
            decision: .accepted, title: "자전거", mode: .cycling, reason: "직접 고름")
        #expect(after == kept.id)
        reviews = try await library.tripReviews().filter { $0.analysisID == next.id && $0.candidateID == kept.id }
        #expect(reviews.count == 2 && reviews.last?.mode == .cycling)
        #expect(try await library.tripReviews().last { $0.analysisID == old.id && $0.candidateID == moves[0].id }?.mode == .cycling)
        // Nothing more to carry.
        _ = try await library.carryTripMoveReview(tripID: id, analysisID: old.id, movementID: moves[0].id)
        #expect(try await library.tripReviews().filter { $0.analysisID == next.id && $0.candidateID == kept.id }.count == 2)
    }

    /// The move the itinerary kept selected, or a pinned route's or stage's choice waited on, is found again in
    /// the analysis worked out after a photo was taken out: nothing while that analysis is still to come, and
    /// nothing is written on the way.
    @Test func theSameMoveIsFoundInTheNewAnalysisWithoutWritingAnything() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, old, moves, c) = try await walkedTrip(fixture)
        let id = trip.trip.id
        #expect(try await library.currentTripMovement(tripID: id, analysisID: old.id, movementID: moves[0].id) == moves[0].id)
        _ = try await library.reviewTripCandidate(tripID: id, analysisID: old.id, candidateID: moves[0].id,
            decision: .accepted, title: "걷기", mode: .walking, reason: "직접 고름")
        try await save(library, trip, without: c)
        #expect(try await library.currentTripMovement(tripID: id, analysisID: old.id, movementID: moves[0].id) == nil)
        let next = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true)
        let kept = try #require(next.movements.first { $0.start == moves[0].start && $0.end == moves[0].end })
        let reviews = try await library.tripReviews().count
        #expect(try await library.currentTripMovement(tripID: id, analysisID: old.id, movementID: moves[0].id) == kept.id)
        // B2→C→D became B2→D: the move it became part of.
        let joined = try await library.currentTripMovement(tripID: id, analysisID: old.id, movementID: moves[1].id)
        #expect(joined != nil && joined != kept.id && next.movements.contains { $0.id == joined })
        #expect(try await library.tripReviews().count == reviews)
        // The same from the two workspaces alone, as the screen follows it; a stage's end is found there again.
        let before = try await library.tripWorkspace(tripID: id, analysisID: old.id)
        let after = try await library.tripWorkspace(tripID: id)
        #expect(RecallMovementMatch.movement(moves[0].id, of: before, in: after) == kept.id)
        #expect(RecallMovementMatch.movement(moves[1].id, of: before, in: after) == joined)
        let end = try #require(moves[0].pointIDs.last)
        #expect(RecallMovementMatch.observation(end, of: before, in: after).map(kept.pointIDs.contains) == true)
    }
}
