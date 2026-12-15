import Foundation
import Testing
@testable import JourneyCore

struct RecallPinnedRouteTests {
    @Test func coordinateEntryPreservesOrderedGeometryAndRejectsPartialInput() throws {
        let points = try [coordinate(10.3402, 20.6707), coordinate(10.341, 20.67), coordinate(10.342, 20.671)]
        #expect(try RecallDrawingCoordinateInput.parse(RecallDrawingCoordinateInput.format(points)) == points)
        for invalid in ["12, 45", "12, 45\ninvalid\n13, 46", "12, 45\n95, 46", "12, 45\n12, 45"] {
            #expect(throws: LibraryError.self) { try RecallDrawingCoordinateInput.parse(invalid) }
        }
    }
    @Test func smoothingReducesInteriorNoiseWithoutShiftingEndpointsOrCrossingTheDateLine() throws {
        let stroke = try [coordinate(0, 0), coordinate(0.002, 0.001), coordinate(0, 0.002)]
        let filtered = RecallRouteDrawing.smoothed(stroke)
        #expect(filtered.first == stroke.first && filtered.last == stroke.last)
        #expect(filtered[1].latitude > 0 && filtered[1].latitude < stroke[1].latitude)
        let dateline = try [coordinate(0, 179.9), coordinate(0.001, -179.99), coordinate(0, -179.9)]
        #expect(RecallRouteDrawing.smoothed(dateline) == dateline)
    }
    @Test func drawnGeometryPersistsWithoutNetworkOrObservedClassification() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement, _, _) = try await RecallRouteStagePreviewTests().setup(fixture)
        let trip = workspace.revision.trip
        let drawing = try [coordinate(0, 0), coordinate(0.001, 0.001), coordinate(0, 0.004)]
        let spec = RecallPinnedRouteSpec(pins: [], ignoredObservationIDs: [], exclusions: [],
            mode: .walking, provider: .manualDrawing, drawing: drawing)
        let preview = try await library.prepareRecallPinnedRoute(tripID: trip.id, movementID: movement.id, spec: spec)
        let path = try #require(preview.paths.first)
        #expect(path.geometry == drawing && path.wayIDs.isEmpty && path.snaps.isEmpty && preview.dataset == nil)
        let saved = try await library.acceptRecallPinnedRoute(preview, pathID: path.id, reason: "합성 터미널 이동")
        let reopened = try LibrarySession.open(at: fixture.library)
        let map = try await reopened.recallMapSnapshot(tripID: trip.id, includeRoadCandidates: true)
        #expect(map.map.layers.contains { $0.geometry == drawing && $0.kind == .reviewedHypothesis })
        #expect(map.map.layers.contains { $0.geometry == drawing && $0.attribution == "사용자 직접 입력" && $0.licenseURL == nil })
        let coverage = try await reopened.recallRouteCoverage(tripID: trip.id)
        #expect(coverage.records.contains { $0.id == movement.id && $0.state == .reviewed && $0.detail.contains("사용자가 수정한") })
        let plan = try await reopened.prepareRegionalRecallRoadRouting(tripID: trip.id)
        #expect(plan.preservedMovementIDs.contains(movement.id))
        #expect(!plan.assignments.contains { $0.task.movementID == movement.id })
        #expect(try await reopened.recallPinnedRouteHistory(tripID: trip.id) == [saved])
    }
    @Test func separateDrawingPartsPersistWithoutBridgingTheGap() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement, _, _) = try await RecallRouteStagePreviewTests().setup(fixture)
        let trip = workspace.revision.trip
        let walk = try RecallManualRoutePart(mode: .walking, geometry: [coordinate(0, 0), coordinate(0, 0.001)])
        let reference = RecallManualRoutePart.TaxiReference(airport: "QAQ", wayID: 20)
        let pushback = try RecallManualRoutePart(mode: .flight,
            geometry: [coordinate(0.001, 0.002), coordinate(0.002, 0.003)], taxiReference: reference)
        let parts = [walk, pushback]
        let spec = RecallPinnedRouteSpec(pins: [], ignoredObservationIDs: [], exclusions: [],
            mode: .unknown, provider: .manualDrawing, drawingParts: parts)
        let preview = try await library.prepareRecallPinnedRoute(tripID: trip.id, movementID: movement.id, spec: spec)
        let saved = try await library.acceptRecallPinnedRoute(preview, pathID: nil, reason: "게이트까지 도보, 이후 푸시백")
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.recallPinnedRouteHistory(tripID: trip.id) == [saved])
        let current = try await reopened.tripWorkspace(tripID: trip.id)
        #expect(current.observations.map(\.id) == workspace.observations.map(\.id))
        let routes = try await reopened.journalRoutes(workspace: current, interval: DateInterval(start: trip.start, end: trip.end))
        let source = try #require(routes.first { $0.reviewID == saved.id })
        #expect(source.parts.map(\.mode) == parts.map { $0.mode.rawValue })
        #expect(source.parts.map(\.geometry) == parts.map { Optional($0.geometry) })
        #expect(source.parts.allSatisfy { $0.state == .inferred })
        #expect(source.parts.map(\.taxiReference) == [nil, reference])
        #expect(source.parts[1].notes.contains { $0.contains("실제 푸시백이나 지상 이동을 확인하지 않았습니다") })
        let map = try await reopened.recallMapSnapshot(tripID: trip.id, includeRoadCandidates: true)
        let footLine = try #require(map.map.layers.first { $0.geometry == walk.geometry && $0.manualMode == .walking })
        let taxiLine = try #require(map.map.layers.first { $0.geometry == pushback.geometry && $0.manualMode == .flight })
        #expect(footLine.attribution == "사용자 직접 입력" && footLine.licenseURL == nil)
        #expect(taxiLine.title.contains("항공기 지상 이동") && taxiLine.kind == .reviewedHypothesis)
        #expect(taxiLine.attribution == RecallManualRoutePart.TaxiReference.attribution &&
            taxiLine.licenseURL == RecallManualRoutePart.TaxiReference.licenseURL)
        #expect(map.map.unknownSpans.contains { $0.start == movement.start && $0.end == movement.end && $0.count == 1 })
        #expect(map.map.warnings.contains { $0.contains("직접 그린 선 사이 1곳") })
        let coverage = try await reopened.recallRouteCoverage(tripID: trip.id)
        let row = try #require(coverage.records.first { $0.id == movement.id })
        #expect(row.state == .partial && row.detail.contains("선과 선 사이"))

        let invalid = RecallPinnedRouteSpec(pins: [], ignoredObservationIDs: [], exclusions: [],
            mode: .unknown, provider: .manualDrawing, drawingParts: [walk, .init(mode: .flight, geometry: [])])
        await #expect(throws: (any Error).self) {
            try await reopened.prepareRecallPinnedRoute(tripID: trip.id, movementID: movement.id, spec: invalid)
        }
        #expect(try await reopened.recallPinnedRouteHistory(tripID: trip.id) == [saved])
    }
    @Test func standaloneTaxiDrawingPersistsButCannotDescribeWalking() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement, _, _) = try await RecallRouteStagePreviewTests().setup(fixture)
        let geometry = try [coordinate(0, 0), coordinate(0.001, 0.002)]
        let trip = workspace.revision.trip
        let reference = RecallManualRoutePart.TaxiReference(airport: "QAQ", wayID: 21)
        func spec(_ part: RecallManualRoutePart) -> RecallPinnedRouteSpec {
            .init(pins: [], ignoredObservationIDs: [], exclusions: [], mode: .unknown,
                provider: .manualDrawing, drawingParts: [part])
        }
        await #expect(throws: LibraryError.self) {
            try await library.prepareRecallPinnedRoute(tripID: trip.id, movementID: movement.id,
                spec: spec(.init(mode: .walking, geometry: geometry, taxiReference: reference)))
        }
        let valid = spec(.init(mode: .flight, geometry: geometry, taxiReference: reference))
        let preview = try await library.prepareRecallPinnedRoute(tripID: trip.id, movementID: movement.id, spec: valid)
        let saved = try await library.acceptRecallPinnedRoute(preview, pathID: nil, reason: "합성 유도로 참고선")
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.recallPinnedRouteHistory(tripID: trip.id) == [saved])
        let map = try await reopened.recallMapSnapshot(tripID: trip.id)
        #expect(map.map.layers.contains { $0.geometry == geometry && $0.manualMode == .flight && $0.kind == .reviewedHypothesis })
    }
    func coordinate(_ latitude: Double, _ longitude: Double) throws -> GeoCoordinate { try .init(latitude: latitude, longitude: longitude) }
    func input() throws -> RecallRouteStageInput {
        let source = UUID(), start = Date(timeIntervalSince1970: 1_781_395_200)
        return try .init(points: [0.0, 0.004].enumerated().map { index, longitude in
            TrackObservation(sourceID: source, segmentID: "authored-pin-test", timestamp: start.addingTimeInterval(Double(index) * 600),
                coordinate: try coordinate(0, longitude), accuracyMeters: 5, origin: .recordedTrack, sourcePath: "synthetic")
        })
    }
    func spec(_ input: RecallRouteStageInput, excluding: [RouteExclusionArea] = [], provider: RecallPinnedRouteSpec.Provider = .localNetwork) -> RecallPinnedRouteSpec {
        .init(pins: [.init(title: "출발", coordinate: input.points[0].coordinate, afterObservationID: nil),
            .init(title: "도착", coordinate: input.points[1].coordinate, afterObservationID: input.points[1].id)],
            ignoredObservationIDs: [], exclusions: excluding, mode: .walking, provider: provider, maximumSnapDistance: 5)
    }
    @Test func excludedParkUsesSourceDetourWithoutChordAndPinsNeverBecomeTimedGPS() throws {
        let input = try input()
        let points = try [coordinate(0, 0), coordinate(0, 0.002), coordinate(0, 0.004), coordinate(0.002, 0), coordinate(0.002, 0.004)]
        let nodes = Dictionary(uniqueKeysWithValues: points.enumerated().map { index, point in
            (Int64(index + 1), NetworkNode(id: Int64(index + 1), coordinate: point, tags: [:]))
        })
        let network = RoadNetwork(nodes: nodes, ways: [
            .init(id: 10, nodeIDs: [1, 2, 3], tags: ["highway": "footway"]),
            .init(id: 20, nodeIDs: [1, 4, 5, 3], tags: ["highway": "footway"])], restrictions: [], warnings: [])
        let area = try RouteExclusionArea(title: "합성 공원", vertices: [coordinate(-0.0005, 0.0015), coordinate(-0.0005, 0.0025), coordinate(0.0005, 0.0025), coordinate(0.0005, 0.0015)])
        let constrained = spec(input, excluding: [area])
        let waypoints = try constrained.waypoints(input: input)
        #expect(waypoints.filter { $0.basis == .humanConstraint }.allSatisfy { $0.time == nil })
        #expect(waypoints.filter { $0.basis == .sourceObservation }.map(\.id) == input.points.map(\.id))
        let paths = try RecallPinnedRouter.candidates(in: network, spec: constrained, input: input)
        let path = try #require(paths.first { $0.feasible })
        #expect(path.geometry.contains(points[3]) && path.geometry.contains(points[4]))
        #expect(!path.wayIDs.contains(10) && path.wayIDs.allSatisfy { $0 == 20 })
        #expect(!zip(path.geometry, path.geometry.dropFirst()).contains { area.intersectsSegment(from: $0.0, to: $0.1) })
    }
    @Test func sourceInsideExcludedAreaRequiresExplicitIgnoreAndKeepsOriginalInput() throws {
        let original = try input(), area = try RouteExclusionArea(title: "출발 위치 충돌", vertices: [
            coordinate(-0.001, -0.001), coordinate(-0.001, 0.001), coordinate(0.001, 0.001), coordinate(0.001, -0.001)])
        let pins = [RecallRoutePin(title: "새 출발", coordinate: try coordinate(0.002, 0), afterObservationID: nil),
            RecallRoutePin(title: "도착", coordinate: original.points[1].coordinate, afterObservationID: original.points[1].id)]
        let invalid = RecallPinnedRouteSpec(pins: pins, ignoredObservationIDs: [], exclusions: [area], mode: .walking, provider: .localNetwork)
        #expect(throws: (any Error).self) { try invalid.waypoints(input: original) }
        let corrected = RecallPinnedRouteSpec(pins: pins, ignoredObservationIDs: [original.points[0].id], exclusions: [area], mode: .walking, provider: .localNetwork)
        #expect(try corrected.waypoints(input: original).filter { $0.basis == .sourceObservation }.map(\.id) == [original.points[1].id])
        let originalCoordinate = try coordinate(0, 0)
        #expect(original.points.count == 2 && original.points[0].coordinate == originalCoordinate)
    }
    @Test func untimedViaDurationsAreAggregatedBetweenTimedAnchors() throws {
        let input = try input(), start = input.points[0].timestamp, point = input.points[0].coordinate
        let waypoints: [RecallRouteWaypoint] = [
            .init(id: UUID(), coordinate: point, time: nil, basis: .humanConstraint),
            .init(id: UUID(), coordinate: point, time: start, basis: .sourceObservation),
            .init(id: UUID(), coordinate: point, time: nil, basis: .humanConstraint),
            .init(id: UUID(), coordinate: point, time: start.addingTimeInterval(60), basis: .sourceObservation),
            .init(id: UUID(), coordinate: point, time: nil, basis: .humanConstraint)]
        let interval = DateInterval(start: start, duration: 100)
        #expect(!RecallPinnedRouter.fitsTimeBounds(waypoints: waypoints, legDurations: [0, 40, 40, 0], interval: interval))
        #expect(RecallPinnedRouter.fitsTimeBounds(waypoints: waypoints, legDurations: [0, 20, 20, 0], interval: interval))
        #expect(!RecallPinnedRouter.fitsTimeBounds(waypoints: waypoints, legDurations: [0, .nan, 20, 0], interval: interval))
    }
    @Test func exclusionValidationCatchesCrossingAndDatelineBoundaries() throws {
        #expect(throws: (any Error).self) { try RouteExclusionArea(title: "자기 교차", vertices: [coordinate(0, 0), coordinate(1, 1), coordinate(0, 1), coordinate(1, 0)]) }
        let area = try RouteExclusionArea(title: "날짜변경선", vertices: [coordinate(-1, 179.9), coordinate(-1, -179.9), coordinate(1, -179.9), coordinate(1, 179.9)])
        #expect(area.contains(try coordinate(0, 180)))
        #expect(!area.contains(try coordinate(0, 0)))
        #expect(area.intersectsSegment(from: try coordinate(0, 179.8), to: try coordinate(0, -179.8)))
    }
    /// A route pinned for Apple to draw, saved by an earlier build: its row is kept, but nothing asks Apple
    /// for routes now, so the move falls back to the roads on this Mac like a move without a pin. A route the
    /// owner drew on the same move still wins.
    @Test func aRoutePinnedForAppleIsKeptButItsMoveFallsBackToTheRoadsOnThisMac() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement, _, _) = try await RecallRouteStagePreviewTests().setup(fixture)
        let tripID = workspace.revision.trip.id
        let unpinned = try await library.prepareOnlineRecallRoadRouting(tripID: tripID)
        let roads = try await library.prepareRegionalRecallRoadRouting(tripID: tripID)
        #expect(roads.assignments.contains { $0.task.movementID == movement.id })
        let input = try await library.prepareRecallRouteStages(tripID: tripID, movementID: movement.id, datasetID: nil,
            boundaries: [.init(endObservationID: movement.pointIDs.last!, mode: .unknown)]).input
        let pins = [RecallRoutePin(title: "출발", coordinate: input.points[0].coordinate, afterObservationID: nil),
            RecallRoutePin(title: "도착", coordinate: input.points.last!.coordinate, afterObservationID: input.points.last!.id)]
        let spec = RecallPinnedRouteSpec(pins: pins, ignoredObservationIDs: [], exclusions: [], mode: .road, provider: .appleDisplayOnly)
        let first = try await library.prepareRecallPinnedRoute(tripID: tripID, movementID: movement.id, spec: spec)
        let other = try LibrarySession.open(at: fixture.library)
        let competing = try await other.prepareRecallPinnedRoute(tripID: tripID, movementID: movement.id, spec: spec)
        let saved = try await library.acceptRecallPinnedRoute(first, pathID: nil, reason: "합성 핀 제약 검토")
        #expect(saved.path == nil && saved.spec == spec)
        await #expect(throws: (any Error).self) { try await other.acceptRecallPinnedRoute(competing, pathID: nil, reason: "오래된 편집") }
        // Kept as it was saved, but it no longer stands for the move.
        #expect(try await other.recallPinnedRouteHistory(tripID: tripID) == [saved])
        #expect(try await other.activeRecallPinnedRouteID(tripID: tripID, movementID: movement.id) == nil)
        let plan = try await other.prepareOnlineRecallRoadRouting(tripID: tripID)
        #expect(!plan.requests.contains { $0.id.hasPrefix("pin:") || $0.points.contains { $0.basis == .humanConstraint } })
        #expect(plan.requests.map(\.id) == unpinned.requests.map(\.id) && plan.requests.map(\.mode) == unpinned.requests.map(\.mode))
        let after = try await other.prepareRegionalRecallRoadRouting(tripID: tripID)
        #expect(!after.preservedMovementIDs.contains(movement.id) && after.assignments.contains { $0.task.movementID == movement.id })
        // The owner's own drawing on the move wins over the automatic roads, as before.
        let drawing = try [coordinate(0, 0), coordinate(0.001, 0.001), coordinate(0, 0.004)]
        let drawn = RecallPinnedRouteSpec(pins: [], ignoredObservationIDs: [], exclusions: [], mode: .walking, provider: .manualDrawing, drawing: drawing)
        let preview = try await other.prepareRecallPinnedRoute(tripID: tripID, movementID: movement.id, spec: drawn)
        let route = try await other.acceptRecallPinnedRoute(preview, pathID: try #require(preview.paths.first).id, reason: "합성 직접 그림")
        #expect(try await other.activeRecallPinnedRouteID(tripID: tripID, movementID: movement.id) == route.id)
        #expect(try await other.prepareRegionalRecallRoadRouting(tripID: tripID).preservedMovementIDs.contains(movement.id))
    }
    @Test func freshPreparationKeepsItsIdentityAndChecksSourceBytesAgain() async throws {
        let f=try ArchiveFixture(); defer { f.clean() }
        let (s,w,_,_,points)=try await RecallRouteStagePreviewTests().setup(f)
        let t=w.revision.trip.id, before=try await s.prepareOnlineRecallRoadRouting(tripID:t)
        let other=try LibrarySession.open(at:f.library)
        let reopened=try await other.prepareOnlineRecallRoadRouting(tripID:t)
        #expect(!before.requests.isEmpty && reopened.fingerprint == before.fingerprint)
        #expect(reopened.requests.map(\.id)==before.requests.map(\.id))
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(Data("different recorded positions".utf8)),.text(points[0].sourceID.uuidString)])
        await #expect(throws:(any Error).self) { try await s.prepareOnlineRecallRoadRouting(tripID:t) }
    }

}
