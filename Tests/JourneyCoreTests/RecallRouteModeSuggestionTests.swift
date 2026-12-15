import Foundation
import Testing
@testable import JourneyCore

struct RecallRouteModeSuggestionTests {
    @Test func ferryNeedsExplicitWaterTransportEvidenceAndRemainsAHypothesis() throws {
        let input = try input()
        let speedOnly = try RecallRouteModeSuggestions.make(input: input, intervals: [])
        #expect(!speedOnly.stages.contains { $0.mode == .ferry || $0.alternatives.contains(.ferry) })
        for label in ["IN_FERRY", "IN_BOAT"] {
            let water = activity(label, from: 0, to: 240)
            let result = try RecallRouteModeSuggestions.make(input: input, intervals: [water])
            #expect(result.stages.count == 1 && result.stages[0].mode == .ferry)
            #expect(result.requiresHumanReview && result.stages[0].evidence.allSatisfy { $0.intervalIDs == [water.id] })
        }
    }
    @Test func busAndSubwayDoNotMergeIntoOneRailStage() throws {
        let bus = activity("IN_BUS", from: 0, to: 120), subway = activity("IN_SUBWAY", from: 120, to: 240)
        let result = try RecallRouteModeSuggestions.make(input: input(), intervals: [bus, subway])
        #expect(result.stages.map(\.mode) == [.road, .rail])
        #expect(result.stages.first?.evidence.allSatisfy { $0.intervalIDs == [bus.id] && $0.reason.contains("버스") } == true)
        #expect(result.stages.last?.evidence.allSatisfy { $0.intervalIDs == [subway.id] } == true)
        #expect(result.requiresHumanReview)
    }
    let source = UUID()
    let start = Date(timeIntervalSince1970: 1_781_395_200)
    func input() throws -> RecallRouteStageInput {
        try RecallRouteStageInput(points: (0...4).map { index in
            TrackObservation(sourceID:source,segmentID:"generated",timestamp:start.addingTimeInterval(Double(index)*60),
                coordinate:try GeoCoordinate(latitude:0,longitude:Double(index)*0.0005),accuracyMeters:5,
                origin:.recordedTrack,sourcePath:"generated/\(index)")
        })
    }
    func activity(_ type: String, from: Double, to: Double) -> SemanticInterval {
        .init(id:UUID(),sourceID:source,sourcePath:"generated/activity",kind:.activity,
            start:start.addingTimeInterval(from),end:start.addingTimeInterval(to),startCoordinate:nil,endCoordinate:nil,
            label:nil,providerType:type,providerProbabilityRaw:"0.9")
    }

    @Test func providerVehicleThenWalkingSuggestsSeparateStagesWithSourceIDsAndUncertainTransferWindow() throws {
        let input=try input(),car=activity("IN_PASSENGER_VEHICLE",from:0,to:120),walk=activity("WALKING",from:120,to:240)
        let result=try RecallRouteModeSuggestions.make(input:input,intervals:[car,walk])
        #expect(result.stages.map(\.mode)==[.road,.walking])
        #expect(result.stages[0].observationIDs==input.points[0...2].map(\.id))
        #expect(result.stages[1].observationIDs==input.points[2...4].map(\.id))
        #expect(result.stages[0].evidence.allSatisfy { $0.kind == .providerInterpretation && $0.intervalIDs==[car.id] })
        #expect(result.stages[1].evidence.allSatisfy { $0.kind == .providerInterpretation && $0.intervalIDs==[walk.id] })
        #expect(result.stages[1].transitionWindow?.start==input.points[1].timestamp)
        #expect(result.stages[1].transitionWindow?.end==input.points[3].timestamp)
        #expect(result.requiresHumanReview)
        #expect(!result.method.isEmpty)
    }

    @Test func providerBoundaryBetweenSamplesStaysUnknownAndNoRecordedPointIsDropped() throws {
        let input=try input(),car=activity("IN_PASSENGER_VEHICLE",from:0,to:90),walk=activity("WALKING",from:90,to:240)
        let result=try RecallRouteModeSuggestions.make(input:input,intervals:[car,walk])
        #expect(result.stages.map(\.mode)==[.road,.unknown,.walking])
        #expect(result.stages[1].observationIDs==input.points[1...2].map(\.id))
        #expect(Set(result.stages.flatMap(\.observationIDs))==Set(input.points.map(\.id)))
        #expect(result.stages[1].evidence.contains { $0.kind == .conflictOrGap })
    }

    @Test func contradictoryProviderLabelsCannotChooseOneTransportOrClaimUber() throws {
        let input=try input(),car=activity("IN_PASSENGER_VEHICLE",from:0,to:240),walk=activity("WALKING",from:0,to:240)
        let result=try RecallRouteModeSuggestions.make(input:input,intervals:[car,walk])
        #expect(result.stages.count==1 && result.stages[0].mode == .unknown)
        #expect(result.stages[0].alternatives.contains(.road) && result.stages[0].alternatives.contains(.walking))
        #expect(result.stages[0].evidence.allSatisfy { $0.kind == .conflictOrGap })
        #expect(result.requiresHumanReview)
    }

    @Test func speedWithoutTimelineGivesAlternativesAndNeverAnObservedMode() throws {
        let input=try input()
        let result=try RecallRouteModeSuggestions.make(input:input,intervals:[])
        #expect(result.stages.count==1)
        #expect(result.stages[0].alternatives.contains(.walking) && result.stages[0].alternatives.contains(.road))
        #expect(result.stages[0].evidence.allSatisfy { $0.kind == .speedHypothesis && $0.intervalIDs.isEmpty })
        #expect(result.requiresHumanReview)
    }
}
