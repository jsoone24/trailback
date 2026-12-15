import Foundation
import Testing
@testable import JourneyCore

/// What keeps a trip map quick: day lines simplified per zoom step, long lines cut to the area near
/// the screen, and the library's decoded evidence read once per library state. Synthetic data only.
struct RecallMapSpeedTests {
    /// A road-like line from west to east, `count` points over `kilometres`, with a small wiggle.
    static func road(_ count: Int, kilometres: Double, latitude: Double = 10, longitude: Double = 20) -> [GeoCoordinate] {
        let degrees = kilometres / 111.32 / cos(latitude * .pi / 180)
        return (0..<count).map { index in
            let t = Double(index) / Double(count - 1)
            return try! GeoCoordinate(latitude: latitude + 0.002 * sin(Double(index) * 0.02), longitude: longitude + degrees * t)
        }
    }

    static func window(around point: GeoCoordinate, degrees: Double) -> RecallMapWindow {
        RecallMapWindow(latitude: point.latitude, longitude: point.longitude, latitudeSpan: degrees, longitudeSpan: degrees)
    }

    @Test func theDayMapToleranceIsAboutAPointAtTheZoomStep() {
        #expect(RecallLineSimplifier.dayTolerance(step: nil) == 0)
        #expect(RecallLineSimplifier.dayTolerance(step: 1) == 0)
        #expect(RecallLineSimplifier.dayTolerance(step: 16) == 16)
        #expect(RecallLineSimplifier.dayTolerance(step: 256) == 256)
        // At the zoom a long day opens at (some 300 m a point) its dense road loses most points.
        let line = Self.road(10_000, kilometres: 300)
        let step = RecallLineSimplifier.zoomStep(metresPerPoint: 300)
        let drawn = RecallLineSimplifier.simplify(line, tolerance: RecallLineSimplifier.dayTolerance(step: step))
        #expect(drawn.count * 10 < line.count)
        #expect(drawn.first == line.first && drawn.last == line.last)
    }

    @Test func aLineWithinTheWindowIsDrawnWhole() {
        let line = Self.road(500, kilometres: 5)
        let ranges = RecallLineClipper.ranges(count: line.count, window: Self.window(around: line[250], degrees: 1)) { (line[$0].latitude, line[$0].longitude) }
        #expect(ranges == nil)
    }

    @Test func upCloseOnlyThePartNearTheScreenIsDrawnAndItReachesPastTheEdge() throws {
        let line = Self.road(10_000, kilometres: 300)
        // About 4 km across, a third of the way along.
        let window = Self.window(around: line[3_333], degrees: 0.036)
        let ranges = try #require(RecallLineClipper.ranges(count: line.count, window: window) { (line[$0].latitude, line[$0].longitude) })
        #expect(ranges.count == 1)
        let kept = try #require(ranges.first)
        #expect(kept.contains(3_333))
        #expect(kept.count < 300)
        // The part runs one point past each edge, so the line leaves the window as it does.
        #expect(!window.contains(line[kept.lowerBound]) && !window.contains(line[kept.upperBound]))
        #expect(window.contains(line[kept.lowerBound + 1]) && window.contains(line[kept.upperBound - 1]))
    }

    @Test func aLineThatPassesTwiceIsCutIntoTwoPartsAndAShortGapIsKept() throws {
        // Out east and back west a little further north, both inside the window's band.
        let out = Self.road(1_000, kilometres: 100), back = Array(Self.road(1_000, kilometres: 100, latitude: 10.01).reversed())
        let line = out + back
        let window = Self.window(around: out[500], degrees: 0.05)
        let ranges = try #require(RecallLineClipper.ranges(count: line.count, window: window) { (line[$0].latitude, line[$0].longitude) })
        #expect(ranges.count == 2)
        // A segment that crosses the window with both ends outside it is kept.
        let jump = [try GeoCoordinate(latitude: 10, longitude: 19), try GeoCoordinate(latitude: 10, longitude: 21), try GeoCoordinate(latitude: 10, longitude: 30), try GeoCoordinate(latitude: 10, longitude: 40)]
        let crossing = try #require(RecallLineClipper.ranges(count: jump.count, window: Self.window(around: try GeoCoordinate(latitude: 10, longitude: 20), degrees: 0.1)) { (jump[$0].latitude, jump[$0].longitude) })
        #expect(crossing == [0...1])
    }

    @Test func aLineAcrossTheDateLineIsCutLikeAnyOther() throws {
        let line = (0..<400).map { index -> GeoCoordinate in
            let longitude = 175 + Double(index) * 0.025
            return try! GeoCoordinate(latitude: 0, longitude: longitude > 180 ? longitude - 360 : longitude)
        }
        let window = Self.window(around: try GeoCoordinate(latitude: 0, longitude: -179.5), degrees: 0.2)
        let ranges = try #require(RecallLineClipper.ranges(count: line.count, window: window) { (line[$0].latitude, line[$0].longitude) })
        #expect(ranges.count == 1)
        #expect(ranges[0].contains(220))
        #expect(ranges[0].count < 20)
        // Half the world or more cuts nothing.
        #expect(RecallLineClipper.ranges(count: line.count, window: Self.window(around: line[0], degrees: 200)) { (line[$0].latitude, line[$0].longitude) } == nil)
    }

    @Test func thePanWithinAProjectionKeepsTheLineWindowAndTheStep() throws {
        let first = try #require(RecallMapProjection.make(latitude: 10, longitude: 21, latitudeSpan: 0.03, longitudeSpan: 0.04, width: 640, height: 480))
        let panned = try #require(RecallMapProjection.make(latitude: 10.002, longitude: 21.003, latitudeSpan: 0.03, longitudeSpan: 0.04, width: 640, height: 480, previous: first))
        #expect(panned.lineWindow == first.lineWindow)
        #expect(panned.step == first.step)
        // The window covers the screen with room for a drag of a screen or more on every side.
        #expect(first.lineWindow.latitudeSpan >= 0.03 * 3 && first.lineWindow.longitudeSpan >= 0.04 * 3)
        let far = try #require(RecallMapProjection.make(latitude: 10.2, longitude: 21.3, latitudeSpan: 0.03, longitudeSpan: 0.04, width: 640, height: 480, previous: first))
        #expect(far.lineWindow != first.lineWindow)
    }

    @Test func twoDaysWithAsManyRoutesButOtherRoutesHaveOtherCoverKeys() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let a = [RecallConnectorBuilder.Cover(start: start, end: start + 600, first: try GeoCoordinate(latitude: 1, longitude: 1), last: try GeoCoordinate(latitude: 1, longitude: 2))]
        let b = [RecallConnectorBuilder.Cover(start: start + 86_400, end: start + 87_000, first: try GeoCoordinate(latitude: 1, longitude: 1), last: try GeoCoordinate(latitude: 1, longitude: 2))]
        #expect(RecallConnectorBuilder.Cover.key(a) != RecallConnectorBuilder.Cover.key(b))
        #expect(RecallConnectorBuilder.Cover.key(a) == RecallConnectorBuilder.Cover.key(a))
    }

    @Test func theDecodedEvidenceIsReadOncePerLibraryState() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Temporal cache")
        // Reads repeat only after a write; kept reads are compared afresh in test runs, which is not counted.
        #expect(try await library.probeTemporalReads() == [1, 1, 1, 2, 2])
    }
}

extension LibrarySession {
    /// Reads twice in one read transaction, once in another with no write between, once in a new
    /// one after a write, and once outside any with nothing written since.
    func probeTemporalReads() throws -> [Int] {
        var reads: [Int] = []
        let before = routingMemo.reads[\RoutingMemo.temporal, default: 0]
        try database.execute("BEGIN DEFERRED")
        _ = try temporalSnapshot(); reads.append(routingMemo.reads[\RoutingMemo.temporal, default: 0] - before)
        _ = try temporalSnapshot(); reads.append(routingMemo.reads[\RoutingMemo.temporal, default: 0] - before)
        try database.execute("COMMIT")
        // A later read transaction with nothing written since uses the decoded state again.
        try database.execute("BEGIN DEFERRED")
        _ = try temporalSnapshot(); reads.append(routingMemo.reads[\RoutingMemo.temporal, default: 0] - before)
        try database.execute("COMMIT")
        try database.execute("CREATE TEMP TABLE IF NOT EXISTS probe(x)")
        try database.execute("INSERT INTO probe VALUES (1)")
        try database.execute("BEGIN DEFERRED")
        _ = try temporalSnapshot(); reads.append(routingMemo.reads[\RoutingMemo.temporal, default: 0] - before)
        try database.execute("COMMIT")
        _ = try temporalSnapshot(); reads.append(routingMemo.reads[\RoutingMemo.temporal, default: 0] - before)
        return reads
    }
}
