import Foundation
import Testing

@testable import JourneyCore

struct TripStatisticsTests {
  private let start = Date(timeIntervalSince1970: 1_704_067_200)  // 2024-01-01 00:00 UTC

  private func days(_ count: Int) throws -> [TripRecallDay] {
    try TripRecallDay.days(for: TravelTrip(id: UUID(), title: "합성 여행", start: start,
      end: start.addingTimeInterval(Double(count) * 86_400 - 1), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: []))
  }
  private func photo(_ hours: Double?, _ latitude: Double = 0, _ longitude: Double = 0, located: Bool = true) throws -> TripPhotoMoment {
    TripPhotoMoment(photoID: UUID(), time: hours.map { start.addingTimeInterval($0 * 3600) },
      coordinate: located ? try GeoCoordinate(latitude: latitude, longitude: longitude) : nil,
      locationBasis: located ? .embedded : .unknown, clockRevisionID: nil, locationRevisionID: nil)
  }

  @Test func countsDaysPhotosAndTimesOfEachDay() throws {
    let photos = [try photo(9, 10, 20), try photo(21.5, 10, 20), try photo(33, located: false), try photo(nil)]
    let statistics = TripStatistics(photos: photos, days: try days(3))
    #expect(statistics.dayCount == 3 && statistics.photoCount == 4)
    #expect(statistics.days.map(\.photoCount) == [2, 1, 0])
    #expect(statistics.days[0].firstPhoto == start.addingTimeInterval(9 * 3600))
    #expect(statistics.days[0].lastPhoto == start.addingTimeInterval(21.5 * 3600))
    #expect(statistics.days[2].firstPhoto == nil)
    #expect(statistics.busiestDay?.number == 1)
  }

  @Test func measuresKnownLinksOnlyAndSplitsThemBySavedModeAndFlight() throws {
    let a = try GeoCoordinate(latitude: 10.00, longitude: 20), b = try GeoCoordinate(latitude: 10.01, longitude: 20)
    let c = try GeoCoordinate(latitude: 10.02, longitude: 20)
    let d = try GeoCoordinate(latitude: 13, longitude: 26.4), e = try GeoCoordinate(latitude: 20.8, longitude: 31.6)
    let photos = [
      try photo(9, a.latitude, a.longitude), try photo(9.5, b.latitude, b.longitude), try photo(10, c.latitude, c.longitude),
      try photo(18, c.latitude, c.longitude),
      // Sixteen hours later and 750 km away: a gap the map draws as unknown, never measured.
      try photo(34, d.latitude, d.longitude), try photo(36, d.latitude, d.longitude),
      // A thousand kilometres in an hour: a flight.
      try photo(37, e.latitude, e.longitude),
    ]
    let walk = DateInterval(start: start.addingTimeInterval(9 * 3600), end: start.addingTimeInterval(10 * 3600))
    let statistics = TripStatistics(photos: photos.shuffled(), days: try days(3), savedModes: [.init(interval: walk, mode: .walking)])
    let walked = GeoMath.distance(a, b) + GeoMath.distance(b, c), flown = GeoMath.distance(d, e)
    #expect(abs(statistics.meters - (walked + flown)) < 1)
    #expect(abs((statistics.metersByMode[.walking] ?? 0) - walked) < 1)
    #expect(abs((statistics.metersByMode[.flight] ?? 0) - flown) < 1)
    #expect(statistics.metersByMode[.unknown] == nil)
    #expect(abs(statistics.days[0].meters - walked) < 1 && abs(statistics.days[1].meters - flown) < 1 && statistics.days[2].meters == 0)
    // The same photos give the same figures, whatever their order.
    #expect(statistics == TripStatistics(photos: photos, days: try days(3), savedModes: [.init(interval: walk, mode: .walking)]))
  }

  @Test func countsWrittenDaysOfTheDaysWithSomethingToWrite() throws {
    let days = try days(4)
    let counts = [days[0].id: 3, days[1].id: 0, days[2].id: 5, days[3].id: 1]
    let writing = TripStatistics.writing(days: days, photoCounts: counts, writtenDayIDs: [days[0].id, days[1].id])
    #expect(writing.written == 2 && writing.of == 4 && writing.firstUnwrittenDayID == days[2].id)
    let all = TripStatistics.writing(days: days, photoCounts: counts, writtenDayIDs: Set(days.map(\.id)))
    #expect(all.firstUnwrittenDayID == nil && all.written == 4)
  }

  @Test func countsCalendarDaysInTheTripZoneAndWritesALowerBound() {
    let end = start.addingTimeInterval(12 * 86_400 + 3600)
    #expect(TripStatistics.dayCount(start: start, end: end, timeZoneID: "UTC") == 13)
    #expect(TripStatistics.dayCount(start: end, end: start, timeZoneID: "UTC") == nil)
    #expect(TripStatistics.distanceText(999) == nil)
    #expect(TripStatistics.distanceText(4_380) == "4.3 km 이상")
    #expect(TripStatistics.distanceText(38_900) == "38 km 이상")
    #expect(TripStatistics.distanceText(999_900) == "999 km 이상")
    #expect(TripStatistics.distanceText(1_500_900) == "1,500 km 이상")
    // A long trip's sum is no truer to the kilometre: three figures, still rounded down.
    #expect(TripStatistics.distanceText(33_104_000) == "33,100 km 이상")
    #expect(TripStatistics.distanceText(18_377_000) == "18,300 km 이상")
    #expect(TripStatistics.distanceText(123_456_000) == "123,000 km 이상")
    #expect(TripStatistics.grouped(1_200) == "1,200" && TripStatistics.grouped(37) == "37")
  }

  @Test func photosTheOwnerPutInAnotherDayCountThereAndLeaveTheirCaptureDay() throws {
    let days = try days(4)
    // Two photos taken on day 3 that the owner put in day 2; a placement into a day the trip lacks is ignored.
    let moved = [try photo(57), try photo(58)], stays = try photo(60), first = try photo(9), stray = try photo(10)
    let photos = [first, stray, stays] + moved
    var placements = Dictionary(uniqueKeysWithValues: moved.map { ($0.id, days[1].id) })
    placements[stray.id] = "no-such-day"
    let counts = PhotoDayPlacements.photoCounts(photos, days: days, placements: placements)
    #expect(counts == [days[0].id: 2, days[1].id: 2, days[2].id: 1, days[3].id: 0])
    let statistics = TripStatistics(photos: photos, days: days, placements: placements)
    #expect(statistics.days.map(\.photoCount) == [2, 2, 1, 0])
    // Day 2 holds them without taking their times from another date; day 3 shows only the photo left there.
    #expect(statistics.days[1].firstPhoto == nil && statistics.days[1].lastPhoto == nil)
    #expect(statistics.days[2].firstPhoto == start.addingTimeInterval(60 * 3600) && statistics.days[2].lastPhoto == start.addingTimeInterval(60 * 3600))
    // A day that only received photos counts as one to write about.
    let writing = TripStatistics.writing(days: days, photoCounts: counts, writtenDayIDs: [])
    #expect(writing.of == 3 && writing.firstUnwrittenDayID == days[0].id)
    // Without placements, capture days as before.
    #expect(PhotoDayPlacements.photoCounts(photos, days: days, placements: [:]) == TripRecallDay.photoCounts(times: photos.compactMap(\.time), days: days))
  }

  @Test func theLastDateIsReadWhereTheTripEndedSoAWesternEndKeepsItsLastEvening() throws {
    let eastZone = try #require(TimeZone(identifier: "Asia/Seoul")), westZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    var east = Calendar(identifier: .gregorian); east.timeZone = eastZone
    var west = Calendar(identifier: .gregorian); west.timeZone = westZone
    let savedStart = try #require(east.date(from: DateComponents(year: 2025, month: 3, day: 2)))
    let savedEnd = try #require(east.date(from: DateComponents(year: 2025, month: 3, day: 11, hour: 23, minute: 59, second: 59)))
    // Nothing changed: the saved instants stay, whatever zones the dates are read in.
    let same = TripPeriodDays.period(start: savedStart, end: savedEnd, startZone: eastZone, endZone: eastZone, saved: (savedStart, savedEnd))
    #expect(same.start == savedStart && same.end == savedEnd)
    // The owner picks 3.12 as the last date; the last day was spent sixteen hours behind the departure zone.
    let picked = try #require(west.date(from: DateComponents(year: 2025, month: 3, day: 12, hour: 12)))
    let evening = try #require(west.date(from: DateComponents(year: 2025, month: 3, day: 12, hour: 21)))
    let read = TripPeriodDays.period(start: savedStart, end: picked, startZone: eastZone, endZone: westZone, saved: (savedStart, savedEnd))
    #expect(read.start == savedStart)
    #expect(west.dateComponents([.month, .day, .hour, .minute, .second], from: read.end) == DateComponents(month: 3, day: 12, hour: 23, minute: 59, second: 59))
    #expect(evening <= read.end)
    // Read the same way, the dates are 3.2–3.12, eleven days; read in the departure zone alone the
    // end falls on 3.13 there, one day more than the owner picked.
    #expect(TripStatistics.dayCount(start: read.start, startZoneID: eastZone.identifier, end: read.end, endZoneID: westZone.identifier) == 11)
    #expect(TripStatistics.dayCount(start: read.start, end: read.end, timeZoneID: eastZone.identifier) == 12)
    // The same date 3.12 picked and read in the departure zone ends while it is still morning in the
    // west, and loses that evening.
    let pickedEast = try #require(east.date(from: DateComponents(year: 2025, month: 3, day: 12, hour: 12)))
    let departure = TripPeriodDays.period(start: savedStart, end: pickedEast, startZone: eastZone, endZone: eastZone, saved: (savedStart, savedEnd))
    #expect(evening > departure.end)
    // The first date is read where the trip began: a new start is that date's midnight there.
    let newStart = try #require(east.date(from: DateComponents(year: 2025, month: 3, day: 1, hour: 15)))
    let earlier = TripPeriodDays.period(start: newStart, end: savedEnd, startZone: eastZone, endZone: westZone, saved: (savedStart, savedEnd))
    #expect(east.dateComponents([.month, .day, .hour], from: earlier.start) == DateComponents(month: 3, day: 1, hour: 0))
  }
}

struct WrittenDayTests {
    @Test func aRecordWithoutWordsIsNotAWrittenDay() throws {
        let trip = UUID()
        let empty = JournalDay(id: UUID(), tripID: trip, day: "2026-06-14", timeZoneID: "UTC", createdAt: Date())
        let written = JournalDay(id: UUID(), tripID: trip, day: "2026-06-15", timeZoneID: "UTC", createdAt: Date())
        func revision(_ day: JournalDay, cells: [JournalCell]) -> JournalRevision {
            JournalRevision(id: UUID(), journalID: day.id, title: "하루", narrative: "", photoIDs: [], knowledgeIDs: [], visitIDs: [],
                routeIDs: [], sources: .init(version: "test", tripRevisionID: UUID(), tripTitle: "여행", photos: [], knowledge: [], visits: [], routes: []),
                sourceSignature: nil, aiReferences: nil, cells: cells, origin: .humanEdit, createdAt: Date(),
                supersedesID: nil, restoredFromID: nil)
        }
        let snapshot = JournalSnapshot(days: [empty, written], revisions: [
            revision(empty, cells: [JournalCell(kind: .note, text: "  "), JournalCell(kind: .photoGroup, text: "공항", origin: .sourceDraft)]),
            revision(written, cells: [JournalCell(kind: .note, text: "바다를 봤다")]),
        ])
        #expect(snapshot.writtenDays(tripID: trip) == ["2026-06-15"])
    }
}
