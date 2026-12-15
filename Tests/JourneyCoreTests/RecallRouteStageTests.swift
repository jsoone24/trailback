import Foundation
import Testing
@testable import JourneyCore

struct RecallRouteStageTests {
    func points() throws -> [TrackObservation] {
        let source = UUID(), start = Date(timeIntervalSince1970: 1_781_395_200)
        return try [(0.0, 0.0), (60.0, 0.006), (120.0, 0.0065), (180.0, 0.007)].map { seconds, longitude in
            TrackObservation(sourceID: source, segmentID: "generated-car-then-walk", timestamp: start.addingTimeInterval(seconds),
                coordinate: try GeoCoordinate(latitude: 0, longitude: longitude), accuracyMeters: 5,
                origin: .recordedTrack, sourcePath: "Generated-stage-track.gpx")
        }
    }

    @Test func vehicleThenWalkingSharesOnlyTheRecordedTransferAndRetainsEveryObservation() throws {
        let observed = try points(), input = try RecallRouteStageInput(points: observed)
        let stages = try input.makeStages(boundaries: [
            RecallRouteStageBoundary(endObservationID: observed[1].id, mode: .road),
            RecallRouteStageBoundary(endObservationID: observed[3].id, mode: .walking)])
        #expect(stages.count == 2 && stages[0].mode == .road && stages[1].mode == .walking)
        #expect(stages[0].observationIDs == observed[0...1].map(\.id))
        #expect(stages[1].observationIDs == observed[1...3].map(\.id))
        #expect(Set(stages.flatMap(\.observationIDs)) == Set(observed.map(\.id)))
        #expect(Set(stages[0].observationIDs).intersection(stages[1].observationIDs) == [observed[1].id])
        #expect(input.points == observed)
        let saved = try JSONEncoder().encode(stages)
        #expect(try JSONDecoder().decode([RecallRouteStage].self, from: saved) == stages)
    }

    @Test func boundariesCannotOmitTailSkipOrderRepeatOrUseAForeignPoint() throws {
        let observed = try points(), input = try RecallRouteStageInput(points: observed)
        for boundaries in [
            [RecallRouteStageBoundary](),
            [.init(endObservationID: observed[0].id, mode: .road), .init(endObservationID: observed[3].id, mode: .walking)],
            [.init(endObservationID: observed[1].id, mode: .road)],
            [.init(endObservationID: observed[2].id, mode: .road), .init(endObservationID: observed[1].id, mode: .walking), .init(endObservationID: observed[3].id, mode: .walking)],
            [.init(endObservationID: UUID(), mode: .road), .init(endObservationID: observed[3].id, mode: .walking)],
            [.init(endObservationID: observed[1].id, mode: .road), .init(endObservationID: observed[1].id, mode: .walking), .init(endObservationID: observed[3].id, mode: .walking)]
        ] {
            #expect(throws: (any Error).self) { try input.makeStages(boundaries: boundaries) }
        }
    }

    @Test func uncertainOrConflictingInputCannotBecomeAPreciseTransfer() throws {
        let observed = try points()
        for bad in [Array(observed.reversed()), [observed[0], observed[0]], Array(observed.prefix(1))] {
            #expect(throws: (any Error).self) { try RecallRouteStageInput(points: bad) }
        }
        let first = observed[0]
        for (origin, accuracy) in [(TrackObservation.Origin.timelineDerived, 5.0), (.reviewedPhotoLocation, 201.0), (.recordedTrack, -1.0)] {
            let invalid = TrackObservation(sourceID: first.sourceID, segmentID: first.segmentID, timestamp: first.timestamp,
                coordinate: first.coordinate, accuracyMeters: accuracy, origin: origin, sourcePath: first.sourcePath, id: first.id)
            #expect(throws: (any Error).self) { try RecallRouteStageInput(points: [invalid] + Array(observed.dropFirst())) }
        }
    }
}
