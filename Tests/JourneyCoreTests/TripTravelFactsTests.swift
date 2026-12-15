import Foundation
import Testing

@testable import JourneyCore

/// Modes the owner says were not used on a trip are never inferred; a hop's own saved mode still wins.
struct TripTravelFactsTests {
    private static let start = Date(timeIntervalSince1970: 1_700_000_000)
    private func point(_ seconds: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
        .init(time: Self.start.addingTimeInterval(seconds), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
    }

    @Test func factsAreKeptAcrossReopenWithoutANewTripRevisionOrAStaleAnalysis() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg")
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.02))
        let (library, trip) = try await helper.trip(fixture)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        // A library made before the facts existed has none: nothing is ruled out.
        #expect(try await library.tripUnusedModes(tripID: trip.trip.id).isEmpty)
        let before = try await library.tripWorkspace(tripID: trip.trip.id)
        #expect(before.unusedModes.isEmpty && before.analysis?.id == analysis.id)
        let saved = try #require(try await library.saveTripUnusedModes(tripID: trip.trip.id, modes: [.flight, .rail]))
        #expect(saved.unusedModes == [.rail, .flight] && saved.supersedesID == nil)
        // The same choice again writes nothing; a change keeps the earlier record behind it.
        #expect(try await library.saveTripUnusedModes(tripID: trip.trip.id, modes: [.rail, .flight]) == nil)
        let next = try #require(try await library.saveTripUnusedModes(tripID: trip.trip.id, modes: [.rail, .ferry]))
        #expect(next.supersedesID == saved.id)
        await #expect(throws: LibraryError.self) { try await library.saveTripUnusedModes(tripID: trip.trip.id, modes: [.road]) }
        await #expect(throws: LibraryError.self) { try await library.saveTripUnusedModes(tripID: UUID(), modes: [.rail]) }
        let reopened = try LibrarySession.open(at: fixture.library)
        let workspace = try await reopened.tripWorkspace(tripID: trip.trip.id)
        #expect(workspace.unusedModes == [.rail, .ferry])
        #expect(workspace.revision.id == before.revision.id && workspace.analysis?.id == analysis.id && !workspace.isAnalysisStale)
    }

    @Test func aDayKeepsItsOwnRuledOutModesBesideTheTripsAndOnlyItsMovesFollowThem() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg")
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.02))
        let (library, trip) = try await helper.trip(fixture)
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        _ = try await library.saveTripUnusedModes(tripID: trip.trip.id, modes: [.flight])
        let first = TripRecallDay(id: "2026-06-14", number: 1, interval: DateInterval(start: Self.start, duration: 86_400))
        let saved = try #require(try await library.saveDayUnusedModes(tripID: trip.trip.id, day: first, modes: [.rail, .ferry]))
        #expect(saved.unusedModes == [.flight] && saved.days?.map(\.dayID) == ["2026-06-14"])
        #expect(try await library.saveDayUnusedModes(tripID: trip.trip.id, day: first, modes: [.ferry, .rail]) == nil)
        await #expect(throws: LibraryError.self) { try await library.saveDayUnusedModes(tripID: trip.trip.id, day: first, modes: [.walking]) }
        // The trip's own choice saved later keeps the day's.
        _ = try await library.saveTripUnusedModes(tripID: trip.trip.id, modes: [.flight, .cycling])
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        #expect(workspace.unusedModes(onDay: "2026-06-14") == [.rail, .ferry])
        #expect(workspace.unusedModes(from: Self.start.addingTimeInterval(3_600), to: Self.start.addingTimeInterval(4_000)) == [.flight, .cycling, .rail, .ferry])
        #expect(workspace.unusedModes(from: Self.start.addingTimeInterval(90_000), to: Self.start.addingTimeInterval(91_000)) == [.flight, .cycling])
        // Nothing ruled out that day any more: the day's record goes.
        let cleared = try #require(try await library.saveDayUnusedModes(tripID: trip.trip.id, day: first, modes: []))
        #expect(cleared.days == nil && cleared.unusedModes == [.flight, .cycling])
    }

    @Test func aRuledOutModeIsNeverOpenedAndTheHopFallsBackToTheRoad() {
        #expect(RecallOnlineRoadPlan.openingMode(railLine: true, scenes: [], meters: 20_000, seconds: 1_200,
            walkable: false, gap: false, unused: [.rail]) == .road)
        #expect(RecallOnlineRoadPlan.openingMode(railLine: true, scenes: [], meters: 600, seconds: 600,
            walkable: true, gap: false, unused: [.rail]) == .walking)
        #expect(RecallOnlineRoadPlan.openingMode(railLine: false, flying: true, scenes: [], meters: 400_000, seconds: 3_600,
            walkable: false, gap: true, unused: [.flight]) == .road)
        // Ruling out another mode changes nothing.
        #expect(RecallOnlineRoadPlan.openingMode(railLine: true, scenes: [], meters: 20_000, seconds: 1_200,
            walkable: false, gap: false, unused: [.ferry, .cycling, .flight]) == .rail)
    }

    @Test func withoutFlightsAFlightSizedHopIsAnUnknownLinkButASavedFlightIsStillDrawn() throws {
        // A walk, then 2,200 km in three hours, then a walk.
        let points = [try point(0, 0, 0), try point(600, 0, 0.003), try point(600 + 3 * 3600, 0, 20), try point(1_200 + 3 * 3600, 0, 20.003)]
        #expect(RecallConnectorBuilder.connectors(points: points, covered: []).map(\.kind) == [.photoOrder, .flight, .photoOrder])
        #expect(RecallConnectorBuilder.connectors(points: points, covered: [], infersFlights: false).map(\.kind) == [.photoOrder, .unknown, .photoOrder])
        let saved = [DateInterval(start: points[1].time, end: points[2].time)]
        #expect(RecallConnectorBuilder.connectors(points: points, flights: saved, covered: [], infersFlights: false).map(\.kind)
            == [.photoOrder, .flight, .photoOrder])
    }

    @Test func aDayWithoutFlightsShowsItsFlightSizedHopAsUnknownWhileOtherDaysStillFly() throws {
        // On each of two days: a walk, then 2,200 km in three hours, then a walk.
        func day(_ offset: Double, from longitude: Double) throws -> [RecallConnectorBuilder.Point] {
            [try point(offset, 0, longitude), try point(offset + 600, 0, longitude + 0.003), try point(offset + 600 + 3 * 3600, 0, longitude + 20),
             try point(offset + 1_200 + 3 * 3600, 0, longitude + 20.003)]
        }
        let first = try day(0, from: 0), second = try day(86_400, from: 20.006)
        let grounded = [DateInterval(start: Self.start, duration: 86_400)]
        // The night between the days is a gap either way.
        #expect(RecallConnectorBuilder.connectors(points: first + second, covered: []).map(\.kind)
            == [.photoOrder, .flight, .photoOrder, .unknown, .photoOrder, .flight, .photoOrder])
        #expect(RecallConnectorBuilder.connectors(points: first + second, covered: [], grounded: grounded).map(\.kind)
            == [.photoOrder, .unknown, .photoOrder, .unknown, .photoOrder, .flight, .photoOrder])
        // The same through the map's call with drawn lines, and a flight the owner saved that day still is one.
        let saved = [DateInterval(start: first[1].time, end: first[2].time)]
        #expect(RecallConnectorBuilder.connectors(points: first, flights: saved, covers: [], grounded: grounded).map(\.kind)
            == [.photoOrder, .flight, .photoOrder])
        #expect(RecallConnectorBuilder.connectors(points: first, covers: [], grounded: grounded).map(\.kind) == [.photoOrder, .unknown, .photoOrder])
    }

    @Test func twoQuickChoicesForADayBothStayAndItsModesFollowTheDayWhenItMoves() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg")
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.02))
        let (library, trip) = try await helper.trip(fixture)
        let id = trip.trip.id
        let day = TripRecallDay(id: "2026-06-14", number: 1, interval: DateInterval(start: Self.start, duration: 86_400))
        // Each choice changes one mode on what is saved, not on what the menu showed before the first was read back.
        _ = try #require(try await library.saveDayUnusedMode(.rail, unused: true, tripID: id, day: day))
        _ = try #require(try await library.saveDayUnusedMode(.ferry, unused: true, tripID: id, day: day))
        #expect(try await library.tripWorkspace(tripID: id).unusedModes(onDay: day.id) == [.rail, .ferry])
        #expect(try await library.saveDayUnusedMode(.ferry, unused: true, tripID: id, day: day) == nil)
        _ = try #require(try await library.saveDayUnusedMode(.rail, unused: false, tripID: id, day: day))
        #expect(try await library.tripWorkspace(tripID: id).unusedModes(onDay: day.id) == [.ferry])
        // The day moves by nine hours (another time zone): its modes go with it, and moves follow them there.
        let moved = TripRecallDay(id: day.id, number: 1, interval: DateInterval(start: Self.start.addingTimeInterval(-9 * 3600), duration: 86_400))
        let before = try await library.tripWorkspace(tripID: id)
        #expect(before.dayUnusedModesDrift(from: [moved]) && !before.dayUnusedModesDrift(from: [day]) && !before.dayUnusedModesDrift(from: []))
        _ = try #require(try await library.alignDayUnusedModes(tripID: id, days: [moved]))
        #expect(try await library.alignDayUnusedModes(tripID: id, days: [moved]) == nil)
        let after = try await library.tripWorkspace(tripID: id)
        #expect(!after.dayUnusedModesDrift(from: [moved]) && after.unusedModes(onDay: day.id) == [.ferry])
        #expect(after.unusedModes(from: Self.start.addingTimeInterval(-8 * 3600), to: Self.start.addingTimeInterval(-7 * 3600)) == [.ferry])
        #expect(after.unusedModes(from: Self.start.addingTimeInterval(16 * 3600), to: Self.start.addingTimeInterval(17 * 3600)).isEmpty)
    }

    @Test func aTripWithoutFlightsShowsItsLongJumpAsAnUnknownHopAndAnOwnersFlightStillWins() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg", time: "2026:06:14 00:00:00", coordinate: (0, 0))
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.02))
        _ = try helper.photo(fixture, "C.jpg", time: "2026:06:14 03:05:00", coordinate: (0, 20))
        _ = try helper.photo(fixture, "D.jpg", time: "2026:06:14 03:10:00", coordinate: (0, 20.02))
        let (library, trip) = try await helper.trip(fixture)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let jump = try #require(analysis.movements.first { movement in
            let longitudes = movement.pointIDs.compactMap { byID[$0]?.coordinate.longitude }
            return (longitudes.max() ?? 0) - (longitudes.min() ?? 0) > 10
        })
        // Read as a flight: the plan leaves it to the map's arc and shows no "?" on it.
        #expect(try RecallRoadRoutingPlan(workspace: workspace).flying == [jump.id])
        #expect(!(try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)).unrouted.contains { $0.movementID == jump.id })
        try await library.saveTripUnusedModes(tripID: trip.trip.id, modes: [.flight])
        let grounded = try await library.tripWorkspace(tripID: trip.trip.id)
        #expect(try RecallRoadRoutingPlan(workspace: grounded).flying.isEmpty)
        let plan = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
        #expect(plan.unrouted.contains { $0.movementID == jump.id })
        #expect(!plan.requests.contains { $0.mode == .flight })
        // The owner's own choice for that hop still wins over the trip's rule.
        _ = try await library.reviewTripCandidate(tripID: trip.trip.id, analysisID: analysis.id, candidateID: jump.id,
            decision: .accepted, title: "Flight", mode: .flight, reason: "owner")
        let chosen = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
        #expect(chosen.requests.contains { $0.movementID == jump.id && $0.mode == .flight && $0.humanSelectedMode })
        #expect(!chosen.unrouted.contains { $0.movementID == jump.id })
    }

    @Test func inferredTrainLinesAreNotDrawnOnATripWithoutTrainsButTheOwnersAre() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg")
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.02))
        let (library, trip) = try await helper.trip(fixture)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first)
        let geometry = [try GeoCoordinate(latitude: 0, longitude: 0), try GeoCoordinate(latitude: 0, longitude: 0.02)]
        for basis in [RecallRailLine.Basis.nearRailway, .owner] {
            let line = RecallRailLine(id: UUID(), tripID: trip.trip.id, analysisID: analysis.id, movementID: movement.id,
                start: movement.start, end: movement.end, geometry: geometry, datasetID: UUID(), basis: basis)
            try await library.insertForTesting(line)
        }
        #expect(try await library.recallRailLines(tripID: trip.trip.id).count == 2)
        try await library.saveTripUnusedModes(tripID: trip.trip.id, modes: [.rail])
        #expect(try await library.recallRailLines(tripID: trip.trip.id).map(\.basis) == [.owner])
        // Taking the rule back brings the inferred line back: nothing was deleted.
        try await library.saveTripUnusedModes(tripID: trip.trip.id, modes: [])
        #expect(try await library.recallRailLines(tripID: trip.trip.id).count == 2)
    }

    @Test func inferredTrainLinesOutliveAnInferenceRunWhileTrainsAreRuledOut() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg")
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.02))
        let (library, trip) = try await helper.trip(fixture)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first)
        let geometry = [try GeoCoordinate(latitude: 0, longitude: 0), try GeoCoordinate(latitude: 0, longitude: 0.02)]
        let line = RecallRailLine(id: UUID(), tripID: trip.trip.id, analysisID: analysis.id, movementID: movement.id,
            start: movement.start, end: movement.end, geometry: geometry, datasetID: UUID(), basis: .nearRailway)
        try await library.insertForTesting(line)
        try await library.saveTripUnusedModes(tripID: trip.trip.id, modes: [.rail])
        // Route refinement runs the inference while trains are ruled out: nothing is inferred or drawn.
        #expect(try await library.inferRecallRailLines(tripID: trip.trip.id).isEmpty)
        #expect(try await library.recallRailLines(tripID: trip.trip.id).isEmpty)
        // Taken back, the line inferred before is there again without another inference.
        try await library.saveTripUnusedModes(tripID: trip.trip.id, modes: [])
        #expect(try await library.recallRailLines(tripID: trip.trip.id) == [line])
        // A hop the owner then saves as another mode does not keep its inferred line through the rule.
        _ = try await library.reviewTripCandidate(tripID: trip.trip.id, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "Drive", mode: .road, reason: "owner")
        try await library.saveTripUnusedModes(tripID: trip.trip.id, modes: [.rail])
        _ = try await library.inferRecallRailLines(tripID: trip.trip.id)
        try await library.saveTripUnusedModes(tripID: trip.trip.id, modes: [])
        #expect(try await library.recallRailLines(tripID: trip.trip.id).isEmpty)
    }
}

private extension LibrarySession {
    func insertForTesting(_ line: RecallRailLine) throws { try database.insert(line, id: line.id, kind: "recallRailLine") }
}
