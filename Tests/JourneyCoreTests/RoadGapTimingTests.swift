import Foundation
import Testing
@testable import JourneyCore

struct RoadGapTimingTests {
    @Test func boundKeepsWorstConsecutivePairAndAccountsForBothPositionErrors() throws {
        let t = Date(timeIntervalSince1970: 0)
        func fix(_ longitude: Double, _ elapsed: Double) throws -> TrackObservation {
            .init(sourceID: UUID(), segmentID: "test", timestamp: t.addingTimeInterval(elapsed),
                  coordinate: try GeoCoordinate(latitude: 0, longitude: longitude), accuracyMeters: 30,
                  origin: .recordedTrack, sourcePath: "synthetic")
        }
        let points = try [fix(0, 0), fix(0.01, 100), fix(0.03, 200)]
        let conflict = try #require(RoadRouter.straightDistanceConflict(points, mode: .walking, maximumSnapDistance: 100))
        #expect(conflict.earlier.id == points[1].id && conflict.later.id == points[2].id && conflict.conflictingPairCount == 2)
        #expect(conflict.recordedSeconds == 100 && (653...656).contains(conflict.minimumSeconds))
        #expect(RoadRouter.straightDistanceConflict(points, mode: .driving, maximumSnapDistance: 100) == nil)
    }
}
