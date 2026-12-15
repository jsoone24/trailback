import Foundation
import Testing
@testable import JourneyCore

/// The trip editor's dates move only what they decide: synthetic photos, trips and records.
struct TripPhotoPeriodDeltaTests {
    private let utc = TimeZone.gmt
    private func photo(_ wall: String?, name: String = "generated.jpg", camera: String? = "Synthetic Camera") -> PhotoRecord {
        PhotoRecord(id: UUID(), sourceID: UUID(), relativePath: name, fingerprint: FileFingerprint(bytes: 1, modified: .distantPast),
            metadata: PhotoMetadata(capturedAt: wall, timezoneOffset: wall == nil ? nil : "+00:00", camera: camera, lens: nil,
                width: 4032, height: 3024, orientation: 1, latitude: nil, longitude: nil), previewIssue: nil, contentDigest: nil)
    }
    private func instant(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    private func temporal(_ clocks: [ClockRevision] = [], points: [TrackObservation] = []) -> TemporalSnapshot {
        TemporalSnapshot(sources: [], points: points, clockRevisions: clocks, locationRevisions: [], intervals: [])
    }
    private func revision(_ id: UUID, _ start: String, _ end: String, _ photos: [PhotoRecord], supersedes: UUID? = nil) -> TripRevision {
        TripRevision(id: UUID(), trip: TravelTrip(id: id, title: "Synthetic", start: instant(start), end: instant(end), timeZoneID: "UTC",
            photoIDs: photos.map(\.id), evidenceSourceIDs: []), createdAt: .distantPast, supersedesID: supersedes)
    }

    @Test func movingTheEndDateAddsFreePhotosAndKeepsThoseTakenOutOrHeldElsewhere() throws {
        let tripID = UUID(), otherID = UUID()
        let member = photo("2026:06:02 10:00:00"), free = photo("2026:06:05 10:00:00"), later = photo("2026:06:07 10:00:00")
        let takenOut = photo("2026:06:03 10:00:00"), elsewhere = photo("2026:06:06 10:00:00"), untimed = photo(nil)
        let first = revision(tripID, "2026-06-01T00:00:00Z", "2026-06-05T23:59:59Z", [member, takenOut])
        // 여행에서 빼기: the photo left while its time lay inside the period.
        let current = revision(tripID, "2026-06-01T00:00:00Z", "2026-06-05T23:59:59Z", [member], supersedes: first.id)
        let other = revision(otherID, "2026-06-06T00:00:00Z", "2026-06-06T23:59:59Z", [elsewhere])
        let trips = TripSnapshot(revisions: [first, other, current], analyses: [], reviews: [])
        let photos = [member, free, later, takenOut, elsewhere, untimed]
        let catalog = TripPhotoPeriodCatalog.make(photos: photos, temporal: temporal(), trips: trips, tripID: tripID,
            members: [member.id], zones: [utc])
        #expect(catalog.takenOut == [takenOut.id])
        let saved = DateInterval(start: current.trip.start, end: current.trip.end)
        // As saved: the free photo inside the period joins; the photo taken out does not come back.
        let same = try #require(catalog.delta(members: [member.id], previous: saved, start: current.trip.start, end: current.trip.end))
        #expect(same.joining == [free.id] && same.leaving.isEmpty)
        #expect(same.inPeriodIDs == [member.id, free.id, takenOut.id])
        // Two more days: the later free photo joins, the one another trip holds stays there.
        let longer = try #require(catalog.delta(members: [member.id], previous: saved, start: current.trip.start, end: instant("2026-06-07T23:59:59Z")))
        #expect(longer.joining == [free.id, later.id])
        #expect(longer.applied(to: [member.id]) == [member.id, free.id, later.id])
        // No known time: never in a period, never joins.
        #expect(!longer.inPeriodIDs.contains(untimed.id))
    }

    @Test func shorterDatesTakeOutOnlyPhotosTheyLeaveOutAndKeepUntimedReceivedEstimatedAndOwnerAdded() throws {
        let tripID = UUID()
        let early = photo("2026:06:01 10:00:00"), late = photo("2026:06:05 10:00:00"), untimed = photo(nil)
        // A messenger copy whose recorded time is the moment it was sent, after the new end.
        let received = photo("2026:06:05 12:00:00", name: "KakaoTalk_20260605_120000000.jpg", camera: nil)
        let estimated = photo("2026:06:05 13:00:00")
        // Added by the owner although taken before the trip.
        let before = photo("2026:05:20 10:00:00")
        let estimate = ClockRevision(id: UUID(), photoID: estimated.id,
            parameters: ClockParameters(estimatedCaptureTime: instant("2026-06-05T13:00:00Z")), createdAt: .distantPast,
            reason: LibrarySession.sharedPhotoTimeReason, supersedesID: nil)
        let members = [early, late, untimed, received, estimated, before]
        let current = revision(tripID, "2026-06-01T00:00:00Z", "2026-06-05T23:59:59Z", members)
        let catalog = TripPhotoPeriodCatalog.make(photos: members, temporal: temporal([estimate]),
            trips: TripSnapshot(revisions: [current], analyses: [], reviews: []), tripID: tripID, members: Set(members.map(\.id)), zones: [utc])
        #expect(catalog.keptMembers == [received.id, estimated.id])
        let delta = try #require(catalog.delta(members: Set(members.map(\.id)), previous: DateInterval(start: current.trip.start, end: current.trip.end),
            start: current.trip.start, end: instant("2026-06-03T23:59:59Z")))
        #expect(delta.leaving == [late.id])
        #expect(delta.applied(to: Set(members.map(\.id))) == [early.id, untimed.id, received.id, estimated.id, before.id])
        // A new trip has no saved period: whatever the dates leave out of its starting photos leaves.
        let fresh = TripPhotoPeriodCatalog.make(photos: [early, before], temporal: temporal(), trips: TripSnapshot(revisions: [], analyses: [], reviews: []),
            tripID: nil, members: [early.id, before.id], zones: [utc])
        #expect(fresh.delta(members: [early.id, before.id], previous: nil, start: current.trip.start, end: current.trip.end)?.leaving == [before.id])
        #expect(catalog.delta(members: [], previous: nil, start: current.trip.end, end: current.trip.start) == nil)
    }

    @Test func aPhotoThatLeftWithTheDatesComesBackWhenTheyReturn() throws {
        let tripID = UUID()
        let inside = photo("2026:06:02 10:00:00"), lastDay = photo("2026:06:05 10:00:00")
        let first = revision(tripID, "2026-06-01T00:00:00Z", "2026-06-05T23:59:59Z", [inside, lastDay])
        // Saved with one day fewer: the last day's photo left because of the dates.
        let shorter = revision(tripID, "2026-06-01T00:00:00Z", "2026-06-04T23:59:59Z", [inside], supersedes: first.id)
        let catalog = TripPhotoPeriodCatalog.make(photos: [inside, lastDay], temporal: temporal(),
            trips: TripSnapshot(revisions: [first, shorter], analyses: [], reviews: []), tripID: tripID, members: [inside.id], zones: [utc])
        #expect(catalog.takenOut.isEmpty)
        let back = try #require(catalog.delta(members: [inside.id], previous: DateInterval(start: shorter.trip.start, end: shorter.trip.end),
            start: first.trip.start, end: first.trip.end))
        #expect(back.joining == [lastDay.id])
    }

    @Test func aPhotoPutInAndTakenBackByUndoStandsAsItDidBefore() throws {
        let tripID = UUID()
        let member = photo("2026:06:02 10:00:00"), library = photo("2026:06:03 10:00:00"), takenOut = photo("2026:06:04 10:00:00")
        let start = "2026-06-01T00:00:00Z", end = "2026-06-05T23:59:59Z"
        let v0 = revision(tripID, start, end, [member, takenOut])
        let v1 = revision(tripID, start, end, [member], supersedes: v0.id)              // 여행에서 빼기
        let v2 = revision(tripID, start, end, [member, library], supersedes: v1.id)     // 사진 넣기
        let v3 = revision(tripID, start, end, [member], supersedes: v2.id)              // ⌘Z
        let v4 = revision(tripID, start, end, [member, takenOut], supersedes: v3.id)    // 사진 넣기
        let v5 = revision(tripID, start, end, [member], supersedes: v4.id)              // ⌘Z
        func catalog(_ revisions: [TripRevision]) -> TripPhotoPeriodCatalog {
            TripPhotoPeriodCatalog.make(photos: [member, library, takenOut], temporal: temporal(),
                trips: TripSnapshot(revisions: revisions, analyses: [], reviews: []), tripID: tripID, members: [member.id], zones: [utc])
        }
        #expect(catalog([v0, v1, v2, v3]).takenOut == [takenOut.id])
        #expect(catalog([v0, v1, v2, v3, v4, v5]).takenOut == [takenOut.id])
        // Still a library photo: new dates take it in.
        let delta = try #require(catalog([v0, v1, v2, v3]).delta(members: [member.id], previous: DateInterval(start: v3.trip.start, end: v3.trip.end),
            start: v3.trip.start, end: v3.trip.end))
        #expect(delta.joining == [library.id])
    }

    @Test func onlyLocationRecordsWithReadingsInThePeriodOverlapIt() throws {
        let inside = UUID(), outside = UUID(), coordinate = try GeoCoordinate(latitude: 0, longitude: 0)
        let points = [
            TrackObservation(sourceID: inside, segmentID: "a", timestamp: instant("2026-05-30T00:00:00Z"), coordinate: coordinate, accuracyMeters: nil, origin: .recordedTrack, sourcePath: "a.gpx"),
            TrackObservation(sourceID: inside, segmentID: "a", timestamp: instant("2026-06-02T00:00:00Z"), coordinate: coordinate, accuracyMeters: nil, origin: .recordedTrack, sourcePath: "a.gpx"),
            TrackObservation(sourceID: outside, segmentID: "b", timestamp: instant("2026-07-01T00:00:00Z"), coordinate: coordinate, accuracyMeters: nil, origin: .recordedTrack, sourcePath: "b.gpx")
        ]
        #expect(TripPhotoPeriodCatalog.overlappingSources(temporal(points: points), start: instant("2026-06-01T00:00:00Z"), end: instant("2026-06-05T23:59:59Z")) == [inside])
        #expect(TripPhotoPeriodCatalog.overlappingSources(temporal(points: points), start: instant("2026-06-05T00:00:00Z"), end: instant("2026-06-01T00:00:00Z")).isEmpty)
    }
}
