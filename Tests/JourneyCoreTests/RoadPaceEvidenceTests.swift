import Foundation
import Testing
@testable import JourneyCore

struct RoadPaceEvidenceTests {
    @Test func tinyMatchedRoadCannotDescribeTheSpeedBetweenDistantObservations() throws {
        let g = try [0.0, 0.00048, 0.00051, 0.001].map { try GeoCoordinate(latitude: 0, longitude: $0) }
        let now = Date(timeIntervalSince1970: 0)
        func point(_ i: Int, _ seconds: Double) -> TrackObservation {
            .init(sourceID: UUID(), segmentID: "a", timestamp: now.addingTimeInterval(seconds),
                  coordinate: g[i], accuracyMeters: nil, origin: .photoGPS, sourcePath: "fixture")
        }
        let meters = GeoMath.distance(g[1], g[2])
        let geometry = [g[1], g[2]]
        func check(_ a: Int, _ b: Int) -> RoadPaceEvidence? {
            RoadPaceEvidence(mode: .walking, meters: meters, points: [point(a,0), point(b,1)][...],
                             minima: [1][...], geometry: geometry)
        }
        let far = try #require(check(0,3))
        #expect((far.shortRoadMatch?.startOffset ?? 0) > 50 && (far.shortRoadMatch?.endOffset ?? 0) > 50)
        #expect((far.shortRoadMatch?.observedSeparation ?? 0) > 100 && !far.needsWalkingReview)
        #expect(check(1,2)?.shortRoadMatch == nil && check(1,2)?.needsWalkingReview == true)
        #expect(check(1,3)?.shortRoadMatch == nil)
    }

    @Test func quickInteriorLegIsNotHiddenByLongStopAndConditionalOnMode() throws {
        let now = Date(timeIntervalSince1970: 0)
        let coordinate = try GeoCoordinate(latitude: 10, longitude: 10)
        let points = [0,1000,1100].map { TrackObservation(sourceID: UUID(), segmentID: "a", timestamp: now.addingTimeInterval(Double($0)), coordinate: coordinate, accuracyMeters: nil, origin: .photoGPS, sourcePath: "fixture") }
        func path(_ mode: RoadMode, _ legs: [Double]) -> NetworkPath {
            .init(id: UUID(), mode: mode, waypointNodeIDs: [1,2,1], nodeIDs: [1,2,1], wayIDs: [2,2],
                  geometry: [], distanceMeters: 540, matchingCost: 540, minimumDurationUnderProfile: legs.reduce(0,+),
                  minimumLegDurations: legs, feasibleUnderProfile: true, method: "fixture", assumptions: [])
        }
        let pace = try #require(RoadPaceEvidence(path: path(.walking,[90,90]), points: points))
        #expect(pace.metersPerSecond < 1 && pace.needsWalkingReview && pace.fastestLeg?.index == 1)
        let prefixed = [points[0]] + points
        let clipped = try #require(RoadPaceEvidence(mode: .walking, meters: 540, points: prefixed[1...3], minima: [0.0,90,90][1...2]))
        #expect(clipped == pace)
        #expect(!pace.needsWholeWalkReview && pace.fastestLeg?.elapsed == 100 && pace.fastestLeg?.meters == 270)
        #expect(pace.fastestLeg?.lacksEndpointAccuracy == true && pace.fastestLeg?.metersPerSecond == 2.7)
        #expect(RoadPaceEvidence(path: path(.driving,[90,90]), points: points)?.needsWalkingReview == false)
        #expect(RoadPaceEvidence(path: path(.walking,[8,10]), points: points)?.fastestLeg == nil)
        #expect(RoadPaceEvidence(path: path(.walking,[90,90]), points: Array(points.reversed())) == nil)
        #expect(RoadPaceEvidence(mode: .walking, meters: 300, start: now, end: now) == nil)
        #expect(RoadPaceEvidence(mode: .walking, meters: 250, start: now, end: now.addingTimeInterval(100))?.needsWalkingReview == true)
    }
}
