import Foundation
import Testing
@testable import JourneyCore

struct RecallDirectionsQueueTests {
    private let day = 86_400.0
    private func request(_ id: String, at start: Double, legs: Int = 1, minutes: Double = 30) -> RecallOnlineRoadPlan.Request {
        let begin = Date(timeIntervalSince1970: start)
        let points = (0...legs).map { i in
            RecallRouteWaypoint(id: UUID(), coordinate: try! GeoCoordinate(latitude: 35, longitude: 139 + Double(i) / 1000),
                time: begin.addingTimeInterval(Double(i) * minutes * 60 / Double(legs)), basis: .sourceObservation)
        }
        return .init(id: id, movementID: UUID(), stageID: nil, mode: .walking, points: points, exclusions: [],
            humanSelectedMode: false, start: begin, end: begin.addingTimeInterval(minutes * 60))
    }
    private func days(_ numbers: Int...) -> [DateInterval] {
        numbers.map { DateInterval(start: Date(timeIntervalSince1970: Double($0 - 1) * day), duration: day) }
    }

    @Test func wholeTripIsQueuedWithTheDayOnScreenFirstThenLaterThenEarlierDays() {
        let trip = [request("d3", at: 2 * day + 3600), request("d1", at: 3600), request("d2b", at: day + 7200),
                    request("d2a", at: day + 3600), request("d4", at: 3 * day + 60)]
        #expect(RecallDirectionsQueue.ordered(trip, visible: days(2)).map(\.id) == ["d2a", "d2b", "d3", "d4", "d1"])
        // Without a map open, or with the whole trip on screen, the trip is worked in time order.
        #expect(RecallDirectionsQueue.ordered(trip, visible: []).map(\.id) == ["d1", "d2a", "d2b", "d3", "d4"])
        #expect(RecallDirectionsQueue.ordered(trip, visible: days(1, 2, 3, 4)).map(\.id) == ["d1", "d2a", "d2b", "d3", "d4"])
        // Switching days reorders the same work; nothing is dropped.
        #expect(Set(RecallDirectionsQueue.ordered(trip, visible: days(4)).map(\.id)) == Set(trip.map(\.id)))
        #expect(RecallDirectionsQueue.ordered(trip, visible: days(4)).map(\.id) == ["d4", "d1", "d2a", "d2b", "d3"])
    }

    @Test func hopAcrossMidnightCountsForTheDayOnScreenAndTrainRidesAreLeftOut() {
        let late = request("late", at: day - 600, minutes: 30)
        let train = request("train", at: day + 3600, minutes: 60)
        let walk = request("walk", at: day + 9000)
        let rail = [DateInterval(start: Date(timeIntervalSince1970: day + 3590), duration: 3620)]
        #expect(RecallDirectionsQueue.ordered([walk, train, late], visible: days(2), rail: rail).map(\.id) == ["late", "walk"])
    }

    @Test func hopsOfTheShownDayWithoutAStoredRouteComeFirst() {
        let a = request("a", at: day + 3600), b = request("b", at: day + 7200), c = request("c", at: day + 10_800)
        let d3 = request("d3", at: 2 * day + 3600), d1 = request("d1", at: 3600)
        let train = request("train", at: day + 14_400, minutes: 60)
        let rail = [DateInterval(start: train.start, end: train.end)]
        let trip = [c, d1, train, a, d3, b]
        let drawn = [DateInterval(start: a.start, end: a.end), DateInterval(start: c.start.addingTimeInterval(600), duration: 60)]
        let ordered = RecallDirectionsQueue.ordered(trip, visible: days(2), rail: rail, drawn: drawn)
        #expect(ordered.map(\.id) == ["b", "a", "c", "d3", "d1"])
        // Only reordered: every request but the train ride is still there.
        #expect(Set(ordered.map(\.id)) == Set(trip.map(\.id)).subtracting(["train"]))
        #expect(RecallDirectionsQueue.ordered(trip, visible: days(2), rail: rail, drawn: []).map(\.id) == ["a", "b", "c", "d3", "d1"])
        // A stored route on another day leaves the shown day in time order.
        let elsewhere = [DateInterval(start: d3.start, end: d3.end), DateInterval(start: d1.start, end: d1.end)]
        #expect(RecallDirectionsQueue.ordered(trip, visible: days(2), rail: rail, drawn: elsewhere).map(\.id) == ["a", "b", "c", "d3", "d1"])
    }

    @Test func legsFollowTheModeOfTheRequest() {
        let hop = request("hop", at: 0, legs: 3)
        #expect(RecallDirectionsQueue.legIDs(hop, mode: .walking) == ["hop:Walking:0", "hop:Walking:1", "hop:Walking:2"])
        #expect(RecallDirectionsQueue.legIDs(hop, mode: .rail) == ["hop:Rail / transit:local"])
        #expect(RecallDirectionsQueue.legIDs(hop, mode: .flight) == ["hop:Flight:local"])
    }
}
