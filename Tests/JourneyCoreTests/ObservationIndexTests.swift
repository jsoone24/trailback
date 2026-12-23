import Foundation
import Testing
@testable import JourneyCore

/// The index answers what a plain pass over every point answers: the same points in the same order, with or without a time window.
struct ObservationIndexTests {
    private struct Generator { var state: UInt64
        mutating func next() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) } }

    @Test func nearMatchesAPlainPassOverEveryPoint() throws {
        var random = Generator(state: 42)
        let source = UUID(), start = Date(timeIntervalSince1970: 1_700_000_000)
        // Dense in a small area (many points per cell), with repeated times and a few far away.
        var points: [TrackObservation] = []
        for i in 0..<6000 {
            let far = i % 500 == 0
            let latitude = far ? 36 + random.next() : 35 + random.next() * 0.03
            let longitude = far ? 139 + random.next() : 139 + random.next() * 0.03
            let time = start.addingTimeInterval(Double(Int(random.next() * 4000)))   // many equal timestamps
            points.append(TrackObservation(sourceID: source, segmentID: "s", timestamp: time,
                coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), accuracyMeters: 5, origin: .recordedTrack, sourcePath: "p/\(i)"))
        }
        let index = ObservationIndex(points: points)
        func plain(_ coordinate: GeoCoordinate, _ radius: Double, _ window: DateInterval?) -> [TrackObservation] {
            points.filter { point in (window.map { $0.contains(point.timestamp) } ?? true) && GeoMath.distance(coordinate, point.coordinate) <= radius }
                .sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp }
        }
        for _ in 0..<150 {
            let center = try GeoCoordinate(latitude: 35 + random.next() * 0.03, longitude: 139 + random.next() * 0.03)
            let radius = [50.0, 500, 1200, 7000, 120_000][Int(random.next() * 5)]
            let windowStart = start.addingTimeInterval(Double(Int(random.next() * 4000)) - 200)
            let window: DateInterval? = random.next() < 0.2 ? nil : DateInterval(start: windowStart, duration: Double(Int(random.next() * 1200)))
            #expect(index.near(center, radiusMeters: radius, during: window).map(\.id) == plain(center, radius, window).map(\.id))
        }
        // A window that ends exactly at a point's time takes it, and one that starts there takes it.
        let probe = points[1]
        #expect(index.near(probe.coordinate, radiusMeters: 1, during: DateInterval(start: probe.timestamp, duration: 0)).contains { $0.id == probe.id })
        #expect(index.near(probe.coordinate, radiusMeters: 1, during: DateInterval(start: probe.timestamp.addingTimeInterval(-60), duration: 60)).contains { $0.id == probe.id })
        #expect(index.near(probe.coordinate, radiusMeters: .nan).isEmpty)
    }
}
