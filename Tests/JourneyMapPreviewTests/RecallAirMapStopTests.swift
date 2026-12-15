import Testing
import Foundation
@testable import Journey
@testable import JourneyCore

struct RecallAirMapStopTests {
    @Test func overnightEndpointsFollowTheirOwnDaysAndReturnVisitsShareOnePin() throws {
        let a = AirportPlace(id: "A", iata: nil, name: "A", coordinate: try .init(latitude: 10, longitude: 179), country: "", type: "", scheduledService: true)
        let b = AirportPlace(id: "B", iata: nil, name: "B", coordinate: try .init(latitude: 20, longitude: -178), country: "", type: "", scheduledService: true)
        let start = Date(timeIntervalSince1970: 1000)
        func date(_ offset: Double) -> Date { start.addingTimeInterval(offset) }
        func leg(_ id: String, _ from: AirportPlace, _ to: AirportPlace, _ begin: Double, _ end: Double) -> RecallAirLegCandidate {
            .init(id: id, start: date(begin), end: date(end), from: from, to: to, observationIDs: [], airportSourceDigest: "test", minimumDisplacementMeters: 0, assumptions: [])
        }
        let days = [TripRecallDay(id: "1", number: 1, interval: DateInterval(start: start, duration: 86400)),
                    TripRecallDay(id: "2", number: 2, interval: DateInterval(start: date(86400), duration: 86400))]
        let legs = [leg("out", a,b,85000,88000), leg("back", b,a,98000,101000)]
        let all = RecallAirMapStop.visible(legs, days: .init(days: days, included: nil), through: nil)
        #expect(all.map(\.id) == ["A","B"] && all[0].visits.map(\.departing) == [true,false])
        let first = RecallAirMapStop.visible(legs, days: .init(days: days, included: ["1"]), through: nil)
        #expect(first.map(\.id) == ["A"] && first.first?.visits.count == 1)
        let next = RecallAirMapStop.visible(legs, days: .init(days: days, included: ["2"]), through: date(90000))
        #expect(next.map(\.id) == ["B"] && next.first?.visits.map(\.id) == ["out:to"])
        #expect(RecallAirMapStop.visible(legs, days: .init(days: days, included: nil), through: date(86000)).isEmpty)
    }
}
