import Foundation
import Testing
@testable import JourneyCore

struct PhotoDayPlacementTests {
    private let start = Date(timeIntervalSince1970: 1_780_000_000)
    private func days() throws -> [TripRecallDay] {
        let trip = TravelTrip(id: UUID(), title: "Synthetic", start: start, end: start.addingTimeInterval(3 * 86400 - 1),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        return try TripRecallDay.days(for: trip)
    }
    private func moment(_ time: Date?) -> TripPhotoMoment {
        TripPhotoMoment(photoID: UUID(), time: time, coordinate: nil, locationBasis: .unknown, clockRevisionID: nil, locationRevisionID: nil)
    }

    @Test func droppingOnAnotherDayPutsThePhotoThereAndOnItsOwnDayTakesItBack() throws {
        let days = try days()
        let first = moment(days[0].interval.start.addingTimeInterval(3600)), timeless = moment(nil)
        // Taken on day 1, dropped on day 2: shown there, no longer on day 1.
        let moved = PhotoDayPlacements.changes(moving: [first, timeless], to: days[1], placements: [:])
        #expect(moved.count == 1 && moved[first.id] == .some(days[1].id))
        let placements = moved.compactMapValues { $0 }
        #expect(PhotoDayPlacements.shows(photoID: first.id, time: first.time, in: days[1], placements: placements))
        #expect(!PhotoDayPlacements.shows(photoID: first.id, time: first.time, in: days[0], placements: placements))
        #expect(!PhotoDayPlacements.shows(photoID: timeless.id, time: nil, in: days[0], placements: placements))
        // Dropped on day 2 again: nothing changes. Dropped back on day 1: back to its capture day.
        #expect(PhotoDayPlacements.changes(moving: [first], to: days[1], placements: placements).isEmpty)
        let back = PhotoDayPlacements.changes(moving: [first], to: days[0], placements: placements)
        #expect(back.count == 1 && back[first.id] == .some(nil))
        // A placement into a day the trip no longer has falls back to the capture day.
        #expect(PhotoDayPlacements.valid([first.id: "gone"], days: days).isEmpty)
    }

    @Test func aPhotoHeldInABlockStaysInItsDayWhileTheOthersMove() throws {
        let days = try days()
        let inBlock = moment(days[0].interval.start.addingTimeInterval(3600))
        let loose = moment(days[0].interval.start.addingTimeInterval(7200))
        // The block's record keeps its photo, so it is neither drawn in that block and in day 2 at once
        // nor left in a block of a day that no longer shows it.
        let record = JournalItineraryLayout(cells: [
            JournalCell(kind: .photoGroup, title: "바다", photoIDs: [inBlock.id], coverPhotoID: inBlock.id, origin: .human),
            JournalCell(kind: .photoGroup, title: "10:00", photoIDs: [loose.id], coverPhotoID: loose.id, origin: .sourceDraft),
        ])
        #expect(record.claimedPhotoIDs == [inBlock.id])
        let moved = PhotoDayPlacements.changes(moving: [inBlock, loose], to: days[1], placements: [:], held: record.claimedPhotoIDs)
        #expect(moved.count == 1 && moved[loose.id] == .some(days[1].id))
        let placements = moved.compactMapValues { $0 }
        #expect(PhotoDayPlacements.shows(photoID: inBlock.id, time: inBlock.time, in: days[0], placements: placements))
        #expect(PhotoDayPlacements.shows(photoID: loose.id, time: loose.time, in: days[1], placements: placements))
        // Back on day 1 the loose photo returns to its capture day; the held one never left.
        let back = PhotoDayPlacements.changes(moving: [inBlock, loose], to: days[0], placements: placements, held: record.claimedPhotoIDs)
        #expect(back.count == 1 && back[loose.id] == .some(nil))
    }

    @Test func newestChoiceOfTheTripCountsAndGoingBackClearsIt() {
        let trip = UUID(), other = UUID(), a = UUID(), b = UUID(), now = Date()
        let records = [
            PhotoDayPlacement(tripID: trip, photoID: a, dayID: "d2", decidedAt: now),
            PhotoDayPlacement(tripID: trip, photoID: a, dayID: nil, decidedAt: now.addingTimeInterval(1)),
            PhotoDayPlacement(tripID: trip, photoID: b, dayID: "d3", decidedAt: now.addingTimeInterval(2)),
            // An older record reaching the library later does not win.
            PhotoDayPlacement(tripID: trip, photoID: b, dayID: "d1", decidedAt: now),
            PhotoDayPlacement(tripID: other, photoID: a, dayID: "d9", decidedAt: now.addingTimeInterval(5)),
        ]
        #expect(PhotoDayPlacements.current(records, tripID: trip) == [b: "d3"])
    }

    @Test func libraryKeepsPlacementsPerTripAndRefusesPhotosOutsideIt() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try fixture.photo("one.jpg", wallTime: "2026:06:14 10:00:00", longitudeEast: 1.0)
        let library = try LibrarySession.create(at: fixture.library, title: "Synthetic placements")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photo = try #require(try await library.snapshot().photos.first)
        let trip = try await library.saveTrip(title: "Trip", start: Date(timeIntervalSince1970: 1781308800), end: Date(timeIntervalSince1970: 1781568000),
            timeZoneID: "UTC", photoIDs: [photo.id], evidenceSourceIDs: [])
        let empty = try await library.saveTrip(title: "Other", start: Date(timeIntervalSince1970: 1781308800), end: Date(timeIntervalSince1970: 1781568000),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let moved: [UUID: String?] = [photo.id: "2026-06-15"]
        try await library.placePhotosInDays(moved, tripID: trip.trip.id)
        #expect(try await library.photoDayPlacements(tripID: trip.trip.id) == [photo.id: "2026-06-15"])
        #expect(try await library.photoDayPlacements(tripID: empty.trip.id).isEmpty)
        await #expect(throws: (any Error).self) { try await library.placePhotosInDays(moved, tripID: empty.trip.id) }
        let back: [UUID: String?] = [photo.id: nil]
        try await library.placePhotosInDays(back, tripID: trip.trip.id)
        #expect(try await library.photoDayPlacements(tripID: trip.trip.id).isEmpty)
    }
}
