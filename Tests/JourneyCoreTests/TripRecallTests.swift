import Foundation
import Testing
@testable import JourneyCore

struct TripRecallTests {
    @Test func fullTravelPeriodIncludesEmptyDaysAndMidnightBelongsToNextDay() throws {
        let trip = TravelTrip(id: UUID(), title: "여행", start: date("2026-06-14T00:00:00+09:00"), end: date("2026-06-26T23:59:00+09:00"),
            timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: [])
        let days = try TripRecallDay.days(for: trip)
        #expect(days.count == 13 && days.first?.number == 1 && days.last?.number == 13)
        #expect(days.first?.id == "2026-06-14" && days.last?.id == "2026-06-26")
        let midnight = date("2026-06-15T00:00:00+09:00")
        #expect(!days[0].contains(midnight) && days[1].contains(midnight))
        #expect(days[0].overlaps(start: midnight.addingTimeInterval(-60), end: midnight.addingTimeInterval(60)))
        #expect(days[1].overlaps(start: midnight.addingTimeInterval(-60), end: midnight.addingTimeInterval(60)))
        #expect(!days[1].overlaps(start: midnight.addingTimeInterval(-60), end: midnight))
    }
    @Test func civilDaysCrossDSTWithoutDriftingAndZeroLengthEventsBelongOnce() throws {
        let start = date("2026-10-31T12:00:00-04:00")
        let trip = TravelTrip(id: UUID(), title: "가을", start: start, end: date("2026-11-02T12:00:00-05:00"),
            timeZoneID: "America/New_York", photoIDs: [], evidenceSourceIDs: [])
        let days = try TripRecallDay.days(for: trip)
        #expect(days.count == 3 && days[1].interval.duration == 25 * 3600)
        #expect(days[1].overlaps(start: days[1].interval.start, end: days[1].interval.start))
        #expect(!days[0].overlaps(start: days[1].interval.start, end: days[1].interval.start))
        let spring = TravelTrip(id: UUID(), title: "봄", start: date("2026-03-07T12:00:00-05:00"), end: date("2026-03-09T12:00:00-04:00"),
            timeZoneID: "America/New_York", photoIDs: [], evidenceSourceIDs: [])
        #expect(try TripRecallDay.days(for: spring)[1].interval.duration == 23 * 3600)
    }
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
}
