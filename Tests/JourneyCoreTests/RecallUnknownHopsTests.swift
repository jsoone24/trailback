import Foundation
import Testing
@testable import JourneyCore

struct RecallUnknownHopsTests {
    private func point(_ latitude: Double, _ longitude: Double) throws -> GeoCoordinate {
        try GeoCoordinate(latitude: latitude, longitude: longitude)
    }

    @Test func eachReasonIsOneKoreanSentence() {
        let slow = RecallHopLookupFailure(providers: ["OSM"], mode: .road, photoSeconds: 40 * 60, cause: .tooSlow(routeSeconds: 2 * 3600))
        #expect(RecallUnknownHopReason.lookup(slow).sentence == "저장한 지도가 경로를 찾지 못했습니다: 사진 사이 40분, 차로 2시간 거리")
        let none = RecallHopLookupFailure(providers: [], mode: .walking, photoSeconds: 90 * 60, cause: .noRoute)
        #expect(RecallUnknownHopReason.lookup(none).sentence == "길찾기가 경로를 찾지 못했습니다: 사진 사이 1시간 30분")
        let local = RecallHopLookupFailure(providers: ["OSM"], mode: .cycling, photoSeconds: nil, cause: .noRoute)
        #expect(RecallUnknownHopReason.lookup(local).sentence == "저장한 지도가 경로를 찾지 못했습니다")
        let bare = RecallHopLookupFailure(providers: ["OSM"], mode: .walking, photoSeconds: nil, cause: .noMapData)
        #expect(RecallUnknownHopReason.lookup(bare).sentence == "이 지역 지도가 아직 없어 직선으로 이었습니다")
        let boat = RecallHopLookupFailure(providers: ["OSM"], mode: .rail, photoSeconds: nil, cause: .unsupportedMode)
        #expect(RecallUnknownHopReason.lookup(boat).sentence == "기차·지하철은 길찾기로 그릴 수 없습니다")
        let rail = RecallHopLookupFailure(providers: ["OSM"], mode: .rail, photoSeconds: 3600, cause: .noRailway)
        #expect(RecallUnknownHopReason.lookup(rail).sentence == "두 사진을 잇는 선로를 찾지 못했습니다: 사진 사이 1시간")
        #expect(RecallUnknownHopReason.skipped(.longGap, seconds: 8 * 3600, meters: 300).sentence == "6시간 넘게 기록이 없어 길찾기를 하지 않았습니다")
        #expect(RecallUnknownHopReason.skipped(.roadTimeConflict, seconds: 600, meters: 333_000).sentence
            == "사진 사이 10분에 333km라 도로로는 갈 수 없어 길찾기를 하지 않았습니다")
        #expect(RecallUnknownHopReason.connector(seconds: 5 * 3600, meters: 2_500).sentence
            == "사진 사이 5시간, 2.5km 떨어져 있어 어떻게 이동했는지 알 수 없습니다")
        #expect(RecallUnknownHopText.duration(26 * 3600) == "1일 2시간" && RecallUnknownHopText.distance(640) == "640m")
        #expect(RecallUnknownHopText.choices.map(RecallUnknownHopText.choiceTitle) == ["걷기", "차량", "자전거", "기차·지하철", "비행기", "배"])
        #expect(RecallUnknownHopText.choiceTitle(.unknown) == "모름" && RecallUnknownHopText.topic("배") == "배는")
    }

    @Test func theMostTellingCauseWinsAndTheQuickestRouteIsNamed() {
        typealias Failure = RecallHopLookupFailure
        #expect(Failure.preferred(nil, .unreachable) == .unreachable)
        #expect(Failure.preferred(.noMapData, .noRoute) == .noRoute)
        #expect(Failure.preferred(.tooSlow(routeSeconds: 7200), .noRoute) == .tooSlow(routeSeconds: 7200))
        #expect(Failure.preferred(.tooSlow(routeSeconds: 7200), .tooSlow(routeSeconds: 5400)) == .tooSlow(routeSeconds: 5400))
        #expect(Failure.preferred(.noRoute, .unreachable) == .noRoute)
    }

    @Test func theTripsHopsSkipWhatADrawnRouteCoversAndMapsAddOnlyUncoveredUnknownLinks() throws {
        let t = Date(timeIntervalSince1970: 1_000_000)
        let a = try point(10, 20), b = try point(10, 20.1), c = try point(10.5, 20.5), d = try point(11, 21)
        let moveA = UUID(), moveB = UUID(), moveC = UUID()
        let failed = RecallHopLookupFailure(providers: ["OSM"], mode: .road, photoSeconds: 600, cause: .noRoute)
        let candidates: [RecallUnknownHops.Candidate] = [
            .init(id: "r:Road vehicle:0", movementID: moveA, requestID: "r", start: t, end: t.addingTimeInterval(600), from: a, to: b,
                reason: .lookup(failed), acceptsMode: true),
            // A move the plan left out, listed twice: one hop.
            .init(id: "unrouted:B", movementID: moveB, requestID: nil, start: t.addingTimeInterval(3600), end: t.addingTimeInterval(9 * 3600),
                from: b, to: c, reason: .skipped(.longGap, seconds: 8 * 3600, meters: 50_000), acceptsMode: true),
            .init(id: "unrouted:B2", movementID: moveB, requestID: nil, start: t.addingTimeInterval(3600), end: t.addingTimeInterval(9 * 3600),
                from: b, to: c, reason: .skipped(.longGap, seconds: 8 * 3600, meters: 50_000), acceptsMode: true),
            // A failed hop a recorded track draws after all: no "?".
            .init(id: "r2:Walking:0", movementID: moveC, requestID: "r2", start: t.addingTimeInterval(20 * 3600), end: t.addingTimeInterval(21 * 3600),
                from: c, to: d, reason: .lookup(failed), acceptsMode: true)]
        let track: [(start: Date, end: Date)] = [(t.addingTimeInterval(20 * 3600), t.addingTimeInterval(21 * 3600))]
        let table = RecallUnknownHops.table(candidates: candidates, covers: track)
        #expect(table.hops.map(\.id) == ["r:Road vehicle:0", "unrouted:B"])
        #expect(table.hop(request: "r")?.movementID == moveA && table.hop(movement: moveB)?.sentence == "6시간 넘게 기록이 없어 길찾기를 하지 않았습니다")
        #expect(table.hop(request: "r2") == nil)
        // The owner trying a mode on the covered hop sees its own result.
        #expect(RecallUnknownHops.table(candidates: candidates, covers: track, previewing: ["r2"]).hop(request: "r2") != nil)
        // Each hop stands halfway along it.
        #expect(abs(table.hops[0].coordinate.longitude - 20.05) < 0.001 && abs(table.hops[0].coordinate.latitude - 10) < 0.001)

        let links: [RecallUnknownHops.Link] = [
            // The unknown link of the long gap is the same hop.
            .init(start: t.addingTimeInterval(3600), end: t.addingTimeInterval(9 * 3600), from: b, to: c),
            // An unknown link no hop covers takes the move it overlaps most.
            .init(start: t.addingTimeInterval(30 * 3600), end: t.addingTimeInterval(36 * 3600), from: c, to: d)]
        let later = UUID(), lesser = UUID()
        let movements: [RecallUnknownHops.Span] = [
            .init(id: lesser, start: t.addingTimeInterval(29 * 3600), end: t.addingTimeInterval(31 * 3600)),
            .init(id: later, start: t.addingTimeInterval(31 * 3600), end: t.addingTimeInterval(40 * 3600))]
        let badges = RecallUnknownHops.badges(hops: table.hops, links: links, movements: movements)
        #expect(badges.map(\.id) == ["r:Road vehicle:0", "unrouted:B", "unknown:\(t.addingTimeInterval(30 * 3600).timeIntervalSince1970):\(t.addingTimeInterval(36 * 3600).timeIntervalSince1970)"])
        #expect(badges[2].movementID == later && badges[2].requestID == nil && !badges[2].acceptsMode)
        let east = RecallUnknownHops.visible(badges, limit: 60) { $0.longitude > 20.2 }
        #expect(east.map(\.id) == [badges[1].id, badges[2].id])
        #expect(RecallUnknownHops.visible(badges, limit: 1) { _ in true }.map(\.id) == [badges[0].id])
    }

    @Test func thousandsOfLinksAreAnsweredWithoutScanningThemAll() throws {
        let t = Date(timeIntervalSince1970: 0)
        let a = try point(0, 0), b = try point(0, 0.01)
        let links: [RecallUnknownHops.Link] = (0..<2_000).map { index in
            let start = t.addingTimeInterval(Double(index) * 420)
            return RecallUnknownHops.Link(start: start, end: start.addingTimeInterval(30), from: a, to: b)
        }
        let badges = RecallUnknownHops.badges(hops: [], links: links, movements: [])
        #expect(badges.count == 2_000 && badges.allSatisfy { $0.movementID == nil })
        let spans: [(Date, Date)] = (0..<10_000).map { index in
            (t.addingTimeInterval(Double(index) * 60), t.addingTimeInterval(Double(index) * 60 + 30))
        }
        let index = RecallUnknownHops.Index(spans)
        #expect(index.overlapping(t.addingTimeInterval(125), t.addingTimeInterval(200)) == [2, 3])
        #expect(index.overlapping(t.addingTimeInterval(40), t.addingTimeInterval(50)).isEmpty)
    }

    @Test func anOwnerForcedRequestJoinsTheMovesFirstAndLastRecordedPositions() throws {
        let t = Date(timeIntervalSince1970: 2_000_000)
        func observation(_ seconds: Double, _ longitude: Double, origin: TrackObservation.Origin = .photoGPS) throws -> TrackObservation {
            TrackObservation(sourceID: UUID(), segmentID: "s", timestamp: t.addingTimeInterval(seconds), coordinate: try point(1, longitude),
                accuracyMeters: nil, origin: origin, sourcePath: "synthetic")
        }
        let first = try observation(0, 0), middle = try observation(300, 0.5), last = try observation(600, 1)
        let timeline = try observation(900, 2, origin: .timelineDerived)
        let movement = UUID()
        let request = try #require(RecallOnlineRoadPlan.forcedRequest(movementID: movement, points: [last, timeline, middle, first],
            mode: .road, identity: "synthetic"))
        #expect(request.points.map(\.id) == [first.id, last.id] && request.mode == .road && request.humanSelectedMode)
        #expect(request.start == first.timestamp && request.end == last.timestamp && request.stageID == nil && request.movementID == movement)
        #expect(request.hopKey == "\(movement.uuidString):")
        // The same choice for the same move is the same request; another mode is another.
        #expect(RecallOnlineRoadPlan.forcedRequest(movementID: movement, points: [first, last], mode: .road, identity: "synthetic")?.id == request.id)
        #expect(RecallOnlineRoadPlan.forcedRequest(movementID: movement, points: [first, last], mode: .ferry, identity: "synthetic")?.id != request.id)
        #expect(RecallOnlineRoadPlan.forcedRequest(movementID: movement, points: [first, last], mode: .unknown, identity: "synthetic") == nil)
        #expect(RecallOnlineRoadPlan.forcedRequest(movementID: movement, points: [first, timeline], mode: .road, identity: "synthetic") == nil)
    }

    @Test func theOwnersModeDrawsAHopThePlanLeftOutAndStaysThroughAnalysingAgain() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg")
        // Ten minutes and some 330 km later: too fast for any road.
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:10:00", coordinate: (0, 3))
        let (library, trip) = try await helper.trip(fixture)
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let analysis = try #require(workspace.analysis)
        let movement = try #require(analysis.movements.first)
        let automatic = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
        #expect(!automatic.requests.contains { $0.movementID == movement.id })
        // At aircraft speed the map draws a flight arc, so the plan lists no "?" for it.
        #expect(!automatic.unrouted.contains { $0.movementID == movement.id })
        #expect(RecallUnknownHopReason.skipped(.roadTimeConflict, seconds: 600, meters: 333_000).sentence.hasSuffix("도로로는 갈 수 없어 길찾기를 하지 않았습니다"))

        _ = try await library.reviewTripCandidate(tripID: trip.trip.id, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "차량", mode: .road, reason: "합성 지정")
        let chosen = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
        let forced = try #require(chosen.requests.first { $0.movementID == movement.id })
        #expect(forced.mode == .road && forced.humanSelectedMode && forced.points.count == 2)
        #expect(!chosen.unrouted.contains { $0.movementID == movement.id })

        // A new version of the trip is analysed again; the owner's choice is carried to the same move.
        let saved = workspace.revision.trip
        _ = try await library.saveTrip(id: saved.id, title: saved.title + " 2", start: saved.start, end: saved.end,
            timeZoneID: saved.timeZoneID, photoIDs: saved.photoIDs, evidenceSourceIDs: saved.evidenceSourceIDs)
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let again = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
        #expect(again.analysisID != chosen.analysisID)
        #expect(again.requests.contains { $0.mode == .road && $0.humanSelectedMode })
        #expect(again.unrouted.isEmpty)
    }

    @Test func aLongGapIsAQuestionMarkHopUntilTheOwnerSaysHowItWasTravelled() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg")
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 23:00:00", coordinate: (0, 0.004))
        let (library, trip) = try await helper.trip(fixture)
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let plan = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
        let hop = try #require(plan.unrouted.first)
        #expect(hop.reason.sentence == "6시간 넘게 기록이 없어 길찾기를 하지 않았습니다")
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let analysis = try #require(workspace.analysis)
        _ = try await library.reviewTripCandidate(tripID: trip.trip.id, analysisID: analysis.id, candidateID: hop.movementID,
            decision: .accepted, title: "페리", mode: .ferry, reason: "합성 지정")
        let chosen = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
        #expect(chosen.requests.contains { $0.movementID == hop.movementID && $0.mode == .ferry && $0.humanSelectedMode })
        #expect(chosen.unrouted.isEmpty)
        #expect(RecallDirectionsQueue.legIDs(chosen.requests[0], mode: .ferry) == ["\(chosen.requests[0].id):Ferry:local"])
    }

    /// A wide automatic correction is no anchor for a lookup through the move's points. The mode the
    /// owner saves joins the move's two ends instead, and the plan and the itinerary agree on it.
    @Test func theOwnersModeJoinsTheEndsOfAHopWithAnUncertainPosition() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (10.0000, 20.00), camera: "Phone", horizontalError: 5)
        _ = try helper.photo(fixture, "Guess.jpg", time: "2026:06:14 10:08:00", coordinate: (10.0030, 20.00), camera: "Phone", horizontalError: 3_000)
        _ = try helper.photo(fixture, "C.jpg", time: "2026:06:14 10:30:00", coordinate: (10.0100, 20.00), camera: "Phone", horizontalError: 5)
        let (library, trip) = try await helper.trip(fixture)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPS)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let movement = try #require(analysis.movements.first { $0.pointIDs.compactMap { byID[$0] }.contains(where: TripAnalyzer.isUncertainPhotoCorrection) })
        let points = movement.pointIDs.compactMap { byID[$0] }
        let automatic = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
        let hop = try #require(automatic.unrouted.first { $0.movementID == movement.id })
        #expect(hop.acceptsMode && !automatic.requests.contains { $0.movementID == movement.id })
        // Chosen or not, the plan's rule leaves the move out for its uncertain position.
        #expect(try RecallRoadRoutingPlan(workspace: workspace, acceptedModes: [movement.id: .walking]).skipped
            .contains { $0.movementID == movement.id && $0.reason == .uncertainLocation })
        #expect(RecallRoadRoutingPlan.drawnChoices(for: movement, points: points, choices: RecallUnknownHopText.choices)
            == Set(RecallUnknownHopText.choices))

        for mode in [TravelMode.walking, .rail] {
            _ = try await library.reviewTripCandidate(tripID: trip.trip.id, analysisID: analysis.id, candidateID: movement.id,
                decision: .accepted, title: "합성", mode: mode, reason: "합성 지정")
            let chosen = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
            let forced = chosen.requests.filter { $0.movementID == movement.id }
            #expect(forced.count == 1 && forced.first?.mode == mode && forced.first?.humanSelectedMode == true && forced.first?.points.count == 2)
            #expect(!chosen.unrouted.contains { $0.movementID == movement.id })
        }
    }

    /// More photos than one lookup takes as waypoints: the mode the owner saves still draws the move,
    /// by its two ends, as the itinerary says it will.
    @Test func theOwnersModeJoinsTheEndsOfAPhotoOnlyMoveWithTooManyWaypoints() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        // A photo a minute, 55 m apart: a walk of 131 photos.
        for index in 0...130 {
            _ = try helper.photo(fixture, String(format: "P%03d.jpg", index),
                time: String(format: "2026:06:14 %02d:%02d:00", index / 60, index % 60), coordinate: (0, 0.0005 * Double(index + 1)))
        }
        let (library, trip) = try await helper.trip(fixture)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count > 129 })
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let points = movement.pointIDs.compactMap { byID[$0] }
        #expect(RecallRoadRoutingPlan.drawnChoices(for: movement, points: points, choices: [.walking, .road, .cycling])
            == [.walking, .road, .cycling])
        let automatic = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
        #expect(!automatic.requests.contains { $0.movementID == movement.id })
        #expect(automatic.unrouted.first { $0.movementID == movement.id }?.reason == .tooManyWaypoints)

        _ = try await library.reviewTripCandidate(tripID: trip.trip.id, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "도보", mode: .walking, reason: "합성 지정")
        let chosen = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
        let forced = chosen.requests.filter { $0.movementID == movement.id }
        #expect(forced.count == 1 && forced.first?.mode == .walking && forced.first?.humanSelectedMode == true)
        let ends = try #require(RecallOnlineRoadPlan.forcedEndpoints(points))
        #expect(forced.first?.points.map(\.id) == [ends.first.id, ends.last.id])
        #expect(!chosen.unrouted.contains { $0.movementID == movement.id })
    }
}
