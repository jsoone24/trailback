import Foundation
import Testing
#if canImport(MapKit)
import MapKit
#endif
@testable import Journey
@testable import JourneyCore

struct RecallDirectionsBatchTests {
    @MainActor private func finish(_ directions: AppleRecallDirections) async {
        for _ in 0..<500 where directions.isRunning { try? await Task.sleep(for: .milliseconds(10)) }
    }
    /// A request whose hops go east from `longitude`, ten minutes apart, starting at `start`.
    private func request(_ id: String, mode: TravelMode = .walking, longitude: Double, hops: Int = 1,
        start: Date = Date(timeIntervalSince1970: 1_000_000), chosen: Bool = true) throws -> RecallOnlineRoadPlan.Request {
        let points = try (0...hops).map { index in
            RecallRouteWaypoint(id: UUID(), coordinate: try GeoCoordinate(latitude: 35, longitude: longitude + Double(index) * 0.001),
                time: start.addingTimeInterval(Double(index) * 600), basis: .sourceObservation)
        }
        return .init(id: id, movementID: UUID(), stageID: nil, mode: mode, points: points, exclusions: [],
            humanSelectedMode: chosen, start: start, end: start.addingTimeInterval(Double(hops) * 600))
    }
    private func plan(_ requests: [RecallOnlineRoadPlan.Request]) -> RecallOnlineRoadPlan {
        RecallOnlineRoadPlan(tripID: UUID(), tripRevisionID: UUID(), analysisID: UUID(), fingerprint: UUID().uuidString,
            requests: requests, warnings: [])
    }
    private func day(_ request: RecallOnlineRoadPlan.Request) -> [DateInterval] { [DateInterval(start: request.start, end: request.end)] }

    /// A saved mode stands on its row from the moment it is chosen until a plan that carries it is
    /// loaded; a plan made before the save keeps it standing, the plan after its save lets the plan speak.
    @MainActor @Test func aSavedModeStandsUntilThePlanCarriesIt() throws {
        let directions = AppleRecallDirections()
        let guessed = try request("guessed", mode: .walking, longitude: 160, chosen: false)
        func same(_ id: String, _ mode: TravelMode, chosen: Bool) -> RecallOnlineRoadPlan.Request {
            .init(id: id, movementID: guessed.movementID, stageID: nil, mode: mode, points: guessed.points, exclusions: [],
                  humanSelectedMode: chosen, start: guessed.start, end: guessed.end)
        }
        directions.load(plan([guessed]))
        let first = directions.holdWhileSaving(.road, requestID: guessed.id)
        directions.modeOverrides[guessed.id] = .road
        #expect(directions.savingMode(guessed.id) == .road && directions.unsavedMode(guessed) == nil)
        // A plan made before the save was written: the same hop, still guessed, under another id.
        directions.load(plan([same("stillOld", .walking, chosen: false)]))
        #expect(directions.savingMode("stillOld") == .road)
        // A second save of the hop before the first is written: the first one ending does not let it go.
        let second = directions.holdWhileSaving(.cycling, requestID: "stillOld")
        directions.savingFailed(first)
        directions.saveLanded(first)
        #expect(directions.savingMode("stillOld") == .cycling)
        // Written: the next plan speaks for the hop, whatever it carries.
        directions.saveLanded(second)
        #expect(directions.savingMode("stillOld") == .cycling)
        directions.load(plan([same("after", .cycling, chosen: true)]))
        #expect(directions.savingMode("after") == nil)
        // A plan that already carries the save lets it go as soon as it is written.
        let third = directions.holdWhileSaving(.walking, requestID: "after")
        directions.load(plan([same("carried", .walking, chosen: true)]))
        #expect(directions.savingMode("carried") == nil)
        directions.saveLanded(third)
        // ⌘Z or 자동 선택 on the hop lets a waiting save's mode go; a failed save shows the plan's mode again.
        directions.holdWhileSaving(.rail, requestID: "carried")
        directions.releaseHolds(movementID: guessed.movementID)
        #expect(directions.savingMode("carried") == nil)
        let failed = directions.holdWhileSaving(.rail, requestID: "carried")
        directions.savingFailed(failed)
        #expect(directions.savingMode("carried") == nil)
    }

    /// Hops saved one after another while a follow-up waits are followed together: one pass over the
    /// hops saved, each hop's road looked for once with its last mode.
    @MainActor @Test func hopsSavedWhileAFollowUpWaitsAreFollowedTogether() {
        let (a, b) = (UUID(), UUID())
        var follow = HopModeSaves.Follow(tripID: UUID())
        follow.add(a, road: .walking)
        follow.add(b, road: nil)
        follow.add(a, road: .road)
        #expect(follow.moves == [a, b] && !follow.wholeTrip)
        #expect(follow.roads.map(\.0) == [a] && follow.roads.map(\.1) == [.road])
        follow.add(a, road: nil)
        #expect(follow.roads.isEmpty)
        // A saved stage or pinned route names no move: its trains are looked at over the whole trip.
        follow.add(nil, road: nil)
        #expect(follow.wholeTrip)
    }

    /// A walk, drive or ride is drawn only by a road saved on this Mac: the worker draws nothing for it and
    /// its row shows "?" rather than the plan's guess, while the hop stays for the itinerary and the map's "?".
    @MainActor @Test func aWalkDriveOrRideIsNeverDrawnHereAndItsRowShowsAQuestionMark() async throws {
        let directions = AppleRecallDirections()
        let walk = try request("walk", longitude: 150, hops: 3, chosen: false)
        let drive = try request("drive", mode: .road, longitude: 150.1, start: walk.end, chosen: false)
        directions.load(plan([walk, drive]))
        directions.show(pane: AppleRecallDirections.dayPane, intervals: [DateInterval(start: walk.start, end: drive.end)])
        await finish(directions)
        #expect(!directions.isRunning && directions.lines.isEmpty)
        #expect(directions.rowGuess(walk) == nil && directions.rowGuess(drive) == nil && directions.rowGuess(.flight) == .flight)
        #expect(directions.request(walk.id) != nil && directions.request(movement: drive.movementID) != nil)
    }

    @MainActor @Test func aBoatOnTheWaterIsDrawnThroughItsPhotos() async throws {
        let directions = AppleRecallDirections()
        // A harbour cruise opened as a ferry: four photos out and back.
        let cruise = try request("harbourCruise", mode: .ferry, longitude: 176, hops: 3, chosen: false)
        directions.load(plan([cruise]))
        directions.show(pane: AppleRecallDirections.dayPane, intervals: day(cruise))
        await finish(directions)
        let line = try #require(directions.lines.first)
        #expect(directions.lines.count == 1 && line.mode == .ferry && line.provider == nil)
        #expect(line.geometry == cruise.points.map(\.coordinate))
    }

    /// The owner's choice wins: a flight chosen for a move is drawn here, and a mode tried for a walk the
    /// plan guessed replaces its guess.
    @MainActor @Test func theOwnersChosenModeIsDrawnHere() async throws {
        let directions = AppleRecallDirections()
        let flight = try request("flight", mode: .flight, longitude: 153)
        let walk = try request("guessedWalk", longitude: 154, start: flight.end, chosen: false)
        directions.load(plan([flight, walk]))
        await finish(directions)
        #expect(directions.lines.map(\.mode) == [.flight] && directions.lines.first?.provider == nil)
        directions.setMode(.ferry, requestID: walk.id)
        await finish(directions)
        #expect(directions.unsavedMode(walk) == .ferry)
        #expect(Set(directions.linesByRequest.keys) == [flight.id, walk.id] && directions.drawnMode(walk.id) == .ferry)
    }

    @MainActor @Test func resetForgetsThePlanAndItsLines() async throws {
        let directions = AppleRecallDirections()
        let flight = try request("resetFlight", mode: .flight, longitude: 155)
        directions.load(plan([flight]))
        await finish(directions)
        #expect(!directions.lines.isEmpty)
        directions.reset()
        #expect(!directions.isRunning && directions.plan == nil && directions.lines.isEmpty)
    }

    @MainActor @Test func touchingLegsDrawnAlikeBecomeOneLine() throws {
        let t = Date(timeIntervalSince1970: 0)
        func leg(_ index: Int, _ from: Double, _ to: Double, provider: AppleRecallDirections.Provider? = nil) throws -> AppleRecallRouteLine {
            let geometry = try [GeoCoordinate(latitude: 35, longitude: from), GeoCoordinate(latitude: 35, longitude: to)]
            let points = geometry.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            return AppleRecallRouteLine(id: "r:Ferry:\(index)", requestID: "r", movementID: UUID(), mode: .ferry,
                start: t.addingTimeInterval(Double(index) * 600), end: t.addingTimeInterval(Double(index + 1) * 600), geometry: geometry,
                polyline: MKPolyline(coordinates: points, count: points.count), expectedTravelTime: 300, provider: provider)
        }
        let legs: [AppleRecallRouteLine?] = [try leg(0, 148.000, 148.001), try leg(1, 148.001, 148.002), nil,
            try leg(3, 148.003, 148.004), try leg(4, 148.004, 148.005, provider: .openStreetMap), try leg(5, 148.010, 148.011, provider: .openStreetMap)]
        let joined = AppleRecallDirections.joined(legs)
        #expect(joined.map(\.id) == ["r:Ferry:0", "r:Ferry:3", "r:Ferry:4", "r:Ferry:5"])
        #expect(joined[0].geometry.count == 3 && joined[0].end == t.addingTimeInterval(1200) && joined[0].expectedTravelTime == 600)
        #expect(joined.map(\.provider) == [nil, nil, .openStreetMap, .openStreetMap])
    }
    @Test func timeCursorShowsOnlyFinishedLegGeometry() throws {
        let start = Date(timeIntervalSince1970: 0)
        let day = TripRecallDay(id:"one",number:1,interval:.init(start:start,duration:1000))
        let scope = RecallMapDayScope(days:[day],included:[day.id])
        let samples = try [GeoCoordinate(latitude:4,longitude:5),GeoCoordinate(latitude:4.001,longitude:5.002)]
        let coordinates = samples.map { CLLocationCoordinate2D(latitude:$0.latitude,longitude:$0.longitude) }
        let line = AppleRecallRouteLine(id:"leg",requestID:"whole",movementID:UUID(),mode:.walking,start:start,end:start.addingTimeInterval(100),geometry:samples,polyline:MKPolyline(coordinates:coordinates,count:coordinates.count),expectedTravelTime:70)
        #expect(!line.isVisible(in:scope,through:start.addingTimeInterval(99)))
        #expect(line.isVisible(in:scope,through:line.end))
        #expect(line.isVisible(in:scope,through:nil))
    }

    /// A boat drawn here takes the place of a saved road guess only where it runs over all of it; a walk
    /// line never does (none is drawn here), and a reviewed road is never replaced.
    @Test func aBoatReplacesASavedRoadGuessOnlyWhereItCoversIt() throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let points = [try GeoCoordinate(latitude: 35, longitude: 150), try GeoCoordinate(latitude: 35, longitude: 150.003)]
        let guess = RecallMapLayer(id: "guess", dayKey: nil, start: start, end: start.addingTimeInterval(1800), geometry: points,
            observationIDs: [], kind: .unreviewedHypothesis, title: "fixture", attribution: "fixture", licenseURL: nil,
            roadProposalID: UUID(), roadMode: .walking)
        let reviewed = RecallMapLayer(id: "reviewed", dayKey: nil, start: start, end: start.addingTimeInterval(1800), geometry: points,
            observationIDs: [], kind: .reviewedHypothesis, title: "fixture", attribution: "fixture", licenseURL: nil,
            roadProposalID: UUID(), roadMode: .walking)
        func leg(_ index: Int, _ mode: TravelMode = .ferry) -> AppleRecallRouteLine {
            let coordinates = points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            return AppleRecallRouteLine(id: "boat:\(index)", requestID: "boat", movementID: UUID(), mode: mode,
                start: start.addingTimeInterval(Double(index) * 600), end: start.addingTimeInterval(Double(index + 1) * 600),
                geometry: points, polyline: MKPolyline(coordinates: coordinates, count: coordinates.count), expectedTravelTime: 0)
        }
        #expect(AppleRecallRouteLine.replacedGuesses([guess, reviewed], by: [leg(0)], previewing: []).isEmpty)
        #expect(AppleRecallRouteLine.replacedGuesses([guess, reviewed], by: [leg(2), leg(0), leg(1)], previewing: []) == ["guess"])
        #expect(AppleRecallRouteLine.replacedGuesses([guess], by: [leg(0)], previewing: ["boat"]) == ["guess"])
        #expect(AppleRecallRouteLine.replacedGuesses([guess], by: [leg(0, .walking), leg(1, .walking), leg(2, .walking)], previewing: []).isEmpty)
    }
}
