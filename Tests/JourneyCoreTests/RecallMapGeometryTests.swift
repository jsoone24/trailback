import Foundation
import Testing
@testable import JourneyCore

struct RecallMapGeometryTests {
    /// A synthetic wandering walk: `count` points about 15 m apart.
    func walk(_ count: Int, latitude: Double = 37.5, longitude: Double = 20.0, seed: UInt64 = 7) throws -> [GeoCoordinate] {
        var state = seed
        var heading = 0.0, lat = latitude, lon = longitude
        return try (0..<count).map { _ in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            heading += (Double(state >> 33) / Double(1 << 31) - 0.5) * 0.6
            lat += cos(heading) * 0.000_135; lon += sin(heading) * 0.000_17
            return try GeoCoordinate(latitude: lat, longitude: lon)
        }
    }

    @Test func simplifyingKeepsEndsAndOnlyRecordedPointsWithinTheTolerance() throws {
        let line = try walk(2_000)
        let simple = RecallLineSimplifier.simplify(line, tolerance: 20)
        #expect(simple.first == line.first && simple.last == line.last)
        #expect(simple.count < line.count / 4)
        // No made-up point: every kept point is one of the line's own, in order.
        var cursor = line.startIndex
        for point in simple {
            guard let found = line[cursor...].firstIndex(of: point) else { Issue.record("invented point"); return }
            cursor = found
        }
        // A straight line keeps only its ends; a tolerance of zero keeps everything.
        let straight = try (0...50).map { try GeoCoordinate(latitude: 10, longitude: 20 + Double($0) * 0.001) }
        #expect(RecallLineSimplifier.simplify(straight, tolerance: 1).count == 2)
        #expect(RecallLineSimplifier.simplify(line, tolerance: 0).count == line.count)
    }

    @Test func theOverviewToleranceFollowsTheTripsExtent() throws {
        let city = try walk(500)
        let country = try [GeoCoordinate(latitude: 33, longitude: 19), GeoCoordinate(latitude: 38, longitude: 22)]
        let cityTolerance = RecallLineSimplifier.overviewTolerance(city)
        #expect(cityTolerance >= 2 && cityTolerance < 10)
        #expect(RecallLineSimplifier.overviewTolerance(country) > 50)
        #expect(RecallLineSimplifier.overviewTolerance([]) == 0)
    }

    @Test func theHitIndexFindsTheNearestDrawnLineAndItsDay() throws {
        let a = try RecallLineHitIndex.Line(id: "a", dayNumber: 1, geometry: [GeoCoordinate(latitude: 0, longitude: 0), GeoCoordinate(latitude: 0, longitude: 1)])
        let b = try RecallLineHitIndex.Line(id: "b", dayNumber: 2, geometry: [GeoCoordinate(latitude: 0.5, longitude: 0), GeoCoordinate(latitude: 0.5, longitude: 1)])
        let index = try RecallLineHitIndex(lines: [a, b])
        let degree = 1.0 / 360
        #expect(index.nearest(to: try GeoCoordinate(latitude: 0.1, longitude: 0.5), radius: degree * 0.2)?.dayNumber == 1)
        #expect(index.nearest(to: try GeoCoordinate(latitude: 0.45, longitude: 0.5), radius: degree * 0.2)?.id == "b")
        // Beyond the reach of the pointer nothing is hit.
        #expect(index.nearest(to: try GeoCoordinate(latitude: 0.25, longitude: 0.5), radius: degree * 0.1) == nil)
        #expect(index.nearest(to: try GeoCoordinate(latitude: 0, longitude: 3), radius: degree * 0.1) == nil)
        // Zoomed far out the radius exceeds every bucket and the whole drawing is searched.
        #expect(index.nearest(to: try GeoCoordinate(latitude: 0, longitude: 3), radius: degree * 5)?.id == "a")
    }

    /// Three moves joined into one drawn line, east along the equator: a click opens the piece under
    /// the pointer with its own time and move, not the move found at the line's middle.
    @Test func aClickOnAJoinedLineFindsThePieceUnderThePointer() throws {
        let m1 = UUID(), m2 = UUID(), m3 = UUID()
        let t0 = Date(timeIntervalSince1970: 1_781_395_200)
        func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
        func east(_ degrees: Double) throws -> GeoCoordinate { try GeoCoordinate(latitude: 0, longitude: degrees) }
        let pieces = try [RecallLinePiece(start: at(0), end: at(10), movementID: m1, geometry: [east(0), east(0.01)]),
                          RecallLinePiece(start: at(10), end: at(20), movementID: m2, geometry: [east(0.01), east(0.02)]),
                          RecallLinePiece(start: at(20), end: at(30), movementID: m3, geometry: [east(0.02), east(0.03)])]
        let third = RecallLineHitIndex.nearestPiece(pieces, to: try GeoCoordinate(latitude: 0.0005, longitude: 0.027))
        #expect(third?.movementID == m3)
        #expect(third?.start == at(20) && third?.end == at(30))
        #expect(RecallLineHitIndex.nearestPiece(pieces, to: try east(0.004))?.movementID == m1)
        #expect(RecallLineHitIndex.nearestPiece([], to: try east(0)) == nil)
        // Out and back along one road, drawn a lane apart: how far along the line the pointer is tells
        // the two passes apart, whatever their speeds; without it, the nearer one wins.
        let out = try RecallLinePiece(start: at(0), end: at(60), movementID: m1, geometry: [east(0), east(0.01)])
        let back = try RecallLinePiece(start: at(60), end: at(70), movementID: m2, geometry: [east(0.01), east(0)])
        let lane = 1e-8
        #expect(RecallLineHitIndex.nearestPiece([out, back], to: try east(0.005), tolerance: lane, along: 0.75)?.movementID == m2)
        #expect(RecallLineHitIndex.nearestPiece([out, back], to: try east(0.005), tolerance: lane, along: 0.25)?.movementID == m1)
        // The share of a drawn line before its middle segment's middle: half of it.
        let line = try [east(0), east(0.01), east(0.02), east(0.03)]
        #expect(abs(RecallLineHitIndex.fraction(atSegment: 1, of: line) - 0.5) < 1e-9)
        #expect(abs(RecallLineHitIndex.fraction(atSegment: 2, of: line) - 5.0 / 6) < 1e-9)
    }

    /// A link through photos and the raw records between two of them: one piece from each photo to the
    /// next, shaped by the records, each with its own time.
    @Test func aLinkIsCutIntoPiecesFromPhotoToPhoto() throws {
        let t0 = Date(timeIntervalSince1970: 1_781_395_200)
        func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
        func point(_ minutes: Double, _ east: Double, record: Bool = false) throws -> RecallConnectorBuilder.Point {
            .init(time: at(minutes), coordinate: try GeoCoordinate(latitude: 0, longitude: east), record: record)
        }
        let line = RecallConnectorBuilder.connector(kind: .photoOrder, through: try [point(0, 0), point(5, 0.001, record: true), point(10, 0.002), point(20, 0.003)])
        let pieces = line.pieces
        #expect(pieces.count == 2)
        #expect(pieces.map(\.start) == [at(0), at(10)] && pieces.map(\.end) == [at(10), at(20)])
        #expect(pieces[0].geometry.count == 3 && pieces[1].geometry.count == 2)
        #expect(pieces.allSatisfy { $0.movementID == nil })
    }

    /// A large trip, e.g. ten thousand photos over many weeks. Building is done once per change of
    /// the drawn lines; a query runs for each settled pointer move.
    @Test func aTripOfTenThousandPhotosStaysFastToSimplifyAndHitTest() throws {
        var days: [[GeoCoordinate]] = []
        for day in 0..<80 {
            let latitude = 33 + Double(day % 10) * 0.5, longitude = 126 + Double(day / 10) * 0.3
            days.append(try walk(125, latitude: latitude, longitude: longitude, seed: UInt64(day + 1)))
        }
        let all: [GeoCoordinate] = days.flatMap { $0 }
        #expect(all.count == 10_000)
        let clock = ContinuousClock()
        var simplified: [[GeoCoordinate]] = []
        let simplifying = clock.measure {
            let tolerance = RecallLineSimplifier.overviewTolerance(all)
            simplified = days.map { RecallLineSimplifier.simplify($0, tolerance: tolerance) }
        }
        #expect(simplified.reduce(0) { $0 + $1.count } < all.count / 3)
        var index: RecallLineHitIndex?
        let lines: [RecallLineHitIndex.Line] = days.indices.map { RecallLineHitIndex.Line(id: "\($0)", dayNumber: $0 + 1, geometry: days[$0]) }
        let building = try clock.measure { index = try RecallLineHitIndex(lines: lines) }
        let probes: [GeoCoordinate] = stride(from: 0, to: all.count, by: 10).map { all[$0] }
        var hits = 0
        let querying = clock.measure {
            for probe in probes where index?.nearest(to: probe, radius: 8.0 / 1_000 * (3.0 / 360)) != nil { hits += 1 }
        }
        #expect(hits == probes.count)
        // Generous limits for a debug build on a busy machine; the point is no per-vertex scan.
        #expect(simplifying < .seconds(1))
        #expect(building < .seconds(3))
        #expect(querying / probes.count < .milliseconds(2))
    }

    /// A dense city day inside a trip a continent wide, hovered at city zoom: the query must look
    /// at the few segments near the pointer, not at the whole day's track.
    @Test func aCityZoomQueryInsideAContinentWideTripExaminesOnlyNearbySegments() throws {
        let city = try walk(20_000, latitude: 37.5, longitude: 20.0, seed: 3)
        let far = try [GeoCoordinate(latitude: 10, longitude: -7), GeoCoordinate(latitude: 50, longitude: 33)]
        let index = try RecallLineHitIndex(lines: [.init(id: "far", dayNumber: 1, geometry: far), .init(id: "city", dayNumber: 2, geometry: city)])
        #expect(index.segmentCount == 20_000)
        // 8 pt at about 5 m a point: some 40 m.
        let radius = 40.0 / 40_075_000 / cos(37.5 * .pi / 180)
        var largest = 0, hits = 0
        for probe in stride(from: 0, to: city.count, by: 97).map({ city[$0] }) {
            var examined = 0
            if index.nearest(to: probe, radius: radius, examined: &examined)?.id == "city" { hits += 1 }
            largest = max(largest, examined)
        }
        #expect(hits == (city.count + 96) / 97)
        #expect(largest < 600)
    }

    @Test func zoomingInRefinesTheWholeTripToleranceInAFewSteps() {
        // Seen whole, the trip's own tolerance holds; up close, about a point, in steps of sixteen.
        #expect(RecallLineSimplifier.zoomedTolerance(trip: 1_000, metresPerPoint: nil) == 1_000)
        #expect(RecallLineSimplifier.zoomedTolerance(trip: 1_000, metresPerPoint: 5_000) == 1_000)
        #expect(RecallLineSimplifier.zoomedTolerance(trip: 1_000, metresPerPoint: 20) == 16)
        #expect(RecallLineSimplifier.zoomedTolerance(trip: 1_000, metresPerPoint: 250) == 16)
        #expect(RecallLineSimplifier.zoomedTolerance(trip: 1_000, metresPerPoint: 300) == 256)
        #expect(RecallLineSimplifier.zoomedTolerance(trip: 1_000, metresPerPoint: 10) == 0)
        // Street scale draws every recorded point.
        #expect(RecallLineSimplifier.zoomedTolerance(trip: 1_000, metresPerPoint: 1.5) == 0)
        #expect(RecallLineSimplifier.zoomedTolerance(trip: 0, metresPerPoint: 100) == 0)
    }

    @Test func theZoomStepInUseIsKeptUntilTheScaleIsTwicePastIt() {
        #expect(RecallLineSimplifier.zoomStep(metresPerPoint: nil) == nil)
        #expect(RecallLineSimplifier.zoomStep(metresPerPoint: 20) == 16)
        #expect(RecallLineSimplifier.zoomStep(metresPerPoint: 300) == 256)
        // Just across a boundary in either direction the step in use holds, so zooming back and
        // forth there (or panning north and south) does not swap every line.
        #expect(RecallLineSimplifier.zoomStep(metresPerPoint: 300, previous: 16) == 16)
        #expect(RecallLineSimplifier.zoomStep(metresPerPoint: 500, previous: 16) == 16)
        #expect(RecallLineSimplifier.zoomStep(metresPerPoint: 12, previous: 16) == 16)
        #expect(RecallLineSimplifier.zoomStep(metresPerPoint: 200, previous: 256) == 256)
        // Twice past it, the scale's own step.
        #expect(RecallLineSimplifier.zoomStep(metresPerPoint: 520, previous: 16) == 256)
        #expect(RecallLineSimplifier.zoomStep(metresPerPoint: 7, previous: 16) == 1)
        #expect(RecallLineSimplifier.zoomStep(metresPerPoint: 120, previous: 256) == 16)
        // The tolerance follows the step taken.
        #expect(RecallLineSimplifier.zoomedTolerance(trip: 1_000, step: 16) == 16)
        #expect(RecallLineSimplifier.zoomedTolerance(trip: 1_000, step: 4_096) == 1_000)
        #expect(RecallLineSimplifier.zoomedTolerance(trip: 1_000, step: 1) == 0)
        #expect(RecallLineSimplifier.zoomedTolerance(trip: 1_000, step: nil) == 1_000)
    }

    @Test func aCancelledBuildStops() async {
        let lines = (0..<50).map { day in RecallLineHitIndex.Line(id: "\(day)", dayNumber: day, geometry: (try? walk(2_000, seed: UInt64(day + 1))) ?? []) }
        let task = Task.detached { try RecallLineHitIndex(lines: lines) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
