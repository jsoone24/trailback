import Foundation
import Testing
@testable import JourneyCore

struct RecallEndpointEvidenceTests {
    private func point(_ longitude: Double, _ seconds: Double, _ accuracy: Double?) throws -> RecallRouteCoverage.TimingConflict.Endpoint {
        .init(TrackObservation(sourceID: UUID(), segmentID: "test", timestamp: Date(timeIntervalSince1970: seconds),
            coordinate: try GeoCoordinate(latitude: 0, longitude: longitude), accuracyMeters: accuracy,
            origin: .recordedTrack, sourcePath: "synthetic"))
    }
    @Test func usesShortSeparationAcrossDateLineAndElapsedInstants() throws {
        let first = try point(179.999, 100, nil), last = try point(-179.999, 160, 12)
        let pair = RecallRouteCoverage.EndpointPair(earlier: first, later: last)
        #expect((222...223).contains(pair.separationMeters))
        #expect(pair.seconds == 60)
        #expect(try (13.3...13.4).contains(#require(pair.directKilometersPerHour)))
        #expect(first.accuracyMeters == nil && last.accuracyMeters == 12)
    }
    @Test func ambiguousTimesAndInvalidAccuracyDoNotImplyAnExactSpeed() throws {
        let a = try point(1, 100, -1), b = try point(2, 100, .infinity)
        #expect(a.accuracyMeters == nil && b.accuracyMeters == nil)
        #expect(RecallRouteCoverage.EndpointPair(earlier: a, later: b).directKilometersPerHour == nil)
        let before = try point(2, 90, 0)
        #expect(RecallRouteCoverage.EndpointPair(earlier: a, later: before).directKilometersPerHour == nil)
    }
}
