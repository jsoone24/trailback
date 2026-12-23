import Foundation
import Testing
#if canImport(MapKit)
import MapKit
#endif
@testable import Journey
@testable import JourneyCore

/// 기타 on the map and in the itinerary: a dashed straight line drawn on this Mac, never looked up, and
/// the owner's name wherever a mode would be said. Synthetic requests only.
struct RecallOtherModeMapTests {
    private func otherRequest() throws -> RecallOnlineRoadPlan.Request {
        let start = Date(timeIntervalSince1970: 4_000_000)
        let points = try [(35.0, 147.0), (35.004, 147.012)].enumerated().map { index, value in
            RecallRouteWaypoint(id: UUID(), coordinate: try GeoCoordinate(latitude: value.0, longitude: value.1),
                time: start.addingTimeInterval(Double(index) * 900), basis: .sourceObservation)
        }
        return .init(id: "cable", movementID: UUID(), stageID: nil, mode: .unknown, points: points, exclusions: [],
            humanSelectedMode: true, start: start, end: start.addingTimeInterval(900))
    }

    @MainActor @Test func aNamedMoveIsADashedStraightLineAndNoRoadIsAskedFor() async throws {
        let directions = AppleRecallDirections()
        let request = try otherRequest()
        #expect(request.isOther)
        directions.load(RecallOnlineRoadPlan(tripID: UUID(), tripRevisionID: UUID(), analysisID: UUID(), fingerprint: "other",
            requests: [request], warnings: []))
        directions.show(pane: AppleRecallDirections.dayPane, intervals: [DateInterval(start: request.start, end: request.end)])
        for _ in 0..<500 where directions.isRunning || directions.lines.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        // The line is the two ends joined straight.
        let line = try #require(directions.lines.first)
        #expect(directions.lines.count == 1 && line.requestID == request.id && line.mode == .unknown && line.provider == nil)
        #expect(line.geometry == request.points.map(\.coordinate))
        // It takes the place of a saved road guess on every map, as a boat's line does.
        #expect(AppleRecallRouteLine.drawnHere(line))
        // No "?" for it.
        #expect(directions.unknownHops(coversKey: "none") { [] }.table.hop(request: request.id) == nil)
        // Drawn as an inference: the dashed line, never the faint "미확인" one or a solid one.
        let content = RecallMapLineContent([.init(id: "online:" + line.id, parts: [line.geometry.map {
            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }], dayNumber: 1, dayKey: "d1", look: .roadMatched)],
            overview: false, shownDay: "d1")
        let style = try #require(content.lines.first?.style)
        #expect(style.dash == RecallMapStyle.inferredDash && style.dash != RecallMapStyle.unknownDash)
        // The row reads the same: an inferred line beside the hop.
        #expect(ArchiveStore.hopRow(current: .unknown, drawn: .unknown, shown: nil, guess: nil, unconnected: false).look == .inferred)
    }

    /// However far apart its ends are, a named move's line is the two ends alone: never bowed like a flight.
    @MainActor @Test func aLongNamedMoveIsStillOneStraightLine() throws {
        let start = Date(timeIntervalSince1970: 4_000_000)
        let points = try [(35.0, 147.0), (38.0, 153.0)].enumerated().map { index, value in
            RecallRouteWaypoint(id: UUID(), coordinate: try GeoCoordinate(latitude: value.0, longitude: value.1),
                time: start.addingTimeInterval(Double(index) * 36_000), basis: .sourceObservation)
        }
        let request = RecallOnlineRoadPlan.Request(id: "far", movementID: UUID(), stageID: nil, mode: .unknown, points: points,
            exclusions: [], humanSelectedMode: true, start: start, end: start.addingTimeInterval(36_000))
        #expect(request.isOther && GeoMath.distance(points[0].coordinate, points[1].coordinate) > 500_000)
        let line = try #require(AppleRecallDirections.otherLine(request, id: "far:line"))
        #expect(line.geometry == points.map(\.coordinate) && line.polyline.pointCount == 2)
    }

    @Test func theNameIsSaidWhereAModeWouldBe() {
        #expect(RecallHopCaption.distance("1.2km", other: "케이블카") == "케이블카 · 1.2km")
        #expect(RecallHopCaption.distance("1.2km", other: nil) == "1.2km")
        #expect(RecallHopCaption.text(times: "10:00 → 10:15", places: "산 아래 → 전망대",
            distance: RecallHopCaption.distance("1.2km", other: "케이블카")) == "10:00 → 10:15 · 산 아래 → 전망대 · 케이블카 · 1.2km")
        #expect(RecallStageText.mode(.unknown, other: "케이블카") == "케이블카")
        #expect(RecallStageText.spokenMode(.unknown, other: "케이블카") == "기타 · 케이블카")
        #expect(RecallStageText.symbol(.unknown, other: "케이블카") == "ellipsis.circle")
        #expect(RecallStageText.mapSymbol(.unknown) == "ellipsis.circle")
        // Without a name nothing changes for the modes the app knows, nor for an unknown hop.
        #expect(RecallStageText.mode(.rail, other: nil) == "기차·지하철" && RecallStageText.mode(.unknown, other: nil) == "모름")
        #expect(RecallStageText.symbol(.unknown, other: nil) == "questionmark.circle")
        // A saved stage or a pinned route keeps a mode of its own: no 기타 there.
        #expect(ArchiveStore.takesOther(nil))
    }
}
