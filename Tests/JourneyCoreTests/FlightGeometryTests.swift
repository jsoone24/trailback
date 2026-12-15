import Foundation
import Testing
@testable import JourneyCore

struct FlightGeometryTests {
    @Test func fallbackIsExplicitlyInferredAcrossDatelineAndAntipodesStayUnknown() throws {
        let a = try GeoCoordinate(latitude: 35, longitude: 170), b = try GeoCoordinate(latitude: 40, longitude: -170)
        let route = try FlightGeometryBuilder.greatCircle(from: a, to: b)
        #expect(route.kind == .greatCircleFallback)
        try #require(route.segments.count == 1)
        #expect(route.segments[0].state == .inferred && route.segments[0].geometry.count == 129)
        #expect(GeoMath.distance(try #require(route.segments[0].geometry.first), a) < 0.01)
        #expect(GeoMath.distance(try #require(route.segments[0].geometry.last), b) < 0.01)
        #expect(route.segments[0].geometry.contains { abs($0.longitude) > 179 })
        let unknown = try FlightGeometryBuilder.greatCircle(from: GeoCoordinate(latitude: 0, longitude: 0), to: GeoCoordinate(latitude: 0, longitude: 180))
        #expect(unknown.segments.isEmpty && !unknown.notes.isEmpty)
    }
    @Test func recordedSamplesKeepSourceSegmentsAndGapsInsteadOfInventingConnections() throws {
        let source = UUID(), start = Date(timeIntervalSince1970: 1000)
        let points = try [0.0, 60, 500, 560].enumerated().map { index, seconds in
            TrackObservation(sourceID: source, segmentID: "one", timestamp: start.addingTimeInterval(seconds), coordinate: try GeoCoordinate(latitude: 0, longitude: Double(index) * 0.01), accuracyMeters: 10, origin: .recordedTrack, sourcePath: "synthetic/\(index)")
        }
        let route = try FlightGeometryBuilder.fromTrack(points)
        #expect(route.kind == .recordedTrackSamples && route.gaps.count == 1)
        try #require(route.segments.count == 2)
        #expect(route.segments.allSatisfy { $0.state == .observed && $0.geometry.count == 2 })
        #expect(route.observationIDs == points.map(\.id))
        #expect(route.segments[0].observationIDs == Array(points.prefix(2)).map(\.id))
        #expect(route.segments[1].observationIDs == Array(points.suffix(2)).map(\.id))
    }
    @Test func derivedImplausibleAndSeparateSourceSamplesCannotBecomeAnActualTrack() throws {
        let source = UUID(), start = Date(timeIntervalSince1970: 1000)
        func point(_ seconds: Double, _ lon: Double, origin: TrackObservation.Origin = .recordedTrack, id: UUID? = nil) throws -> TrackObservation {
            TrackObservation(sourceID: id ?? source, segmentID: "one", timestamp: start.addingTimeInterval(seconds), coordinate: try GeoCoordinate(latitude: 0, longitude: lon), accuracyMeters: nil, origin: origin, sourcePath: "synthetic")
        }
        let derived = try [point(0, 0), point(60, 0.01, origin: .timelineDerived), point(120, 0.02)]
        #expect(try FlightGeometryBuilder.fromTrack(derived).segments.isEmpty)
        #expect(try FlightGeometryBuilder.fromTrack([point(0, 0), point(1, 10)]).segments.isEmpty)
        #expect(try FlightGeometryBuilder.fromTrack([point(0, 0), point(60, 0.01, id: UUID())]).segments.isEmpty)
        #expect(throws: (any Error).self) { try FlightGeometryBuilder.fromTrack(derived, maximumGap: -1) }
    }
}
