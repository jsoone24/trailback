import Foundation
import Testing
@testable import JourneyCore

struct RecallPeriodProposalTests {
    private let homeZone = TimeZone(identifier: "Pacific/Palau")!
    private func date(_ string: String) -> Date { ISO8601DateFormatter().date(from: string)! }
    private func photo(_ wall: String?, offset: String? = "+09:00") -> PhotoRecord {
        PhotoRecord(id: UUID(), sourceID: UUID(), relativePath: "generated.jpg", fingerprint: FileFingerprint(bytes: 1, modified: Date(timeIntervalSince1970: 0)),
            metadata: PhotoMetadata(capturedAt: wall, timezoneOffset: offset, camera: nil, lens: nil, width: 1, height: 1, orientation: 1, latitude: nil, longitude: nil), previewIssue: nil, contentDigest: nil)
    }
    private func placed(_ wall: String, offset: String?, at latitude: Double, _ longitude: Double, source: UUID = UUID()) -> PhotoRecord {
        PhotoRecord(id: UUID(), sourceID: source, relativePath: "generated.jpg", fingerprint: FileFingerprint(bytes: 1, modified: Date(timeIntervalSince1970: 0)),
            metadata: PhotoMetadata(capturedAt: wall, timezoneOffset: offset, camera: nil, lens: nil, width: 1, height: 1, orientation: 1, latitude: latitude, longitude: longitude), previewIssue: nil, contentDigest: nil)
    }
    private func filed(_ wall: String?, offset: String? = "+09:00", in source: UUID) -> PhotoRecord {
        PhotoRecord(id: UUID(), sourceID: source, relativePath: "generated.jpg", fingerprint: FileFingerprint(bytes: 1, modified: Date(timeIntervalSince1970: 0)),
            metadata: PhotoMetadata(capturedAt: wall, timezoneOffset: offset, camera: nil, lens: nil, width: 1, height: 1, orientation: 1, latitude: nil, longitude: nil), previewIssue: nil, contentDigest: nil)
    }
    private func temporal(points: [TrackObservation] = [], clocks: [ClockRevision] = []) -> TemporalSnapshot {
        TemporalSnapshot(sources: [], points: points, clockRevisions: clocks, locationRevisions: [], intervals: [])
    }

    @Test func photoOnlyWithoutGPSProposesCivilDaysAndLeavesUnknownClocksUnqualified() throws {
        let photos = [photo("2026:06:26 02:00:00"), photo("2026:06:14 23:15:30"), photo("2026:06:06 12:00:00", offset: nil), photo(nil), photo("2026:04:31 00:00:00")]
        let result = RecallPeriodProposal.make(photos: photos, temporal: temporal(), timeZone: homeZone)
        #expect(result.basis == .photoClocks && result.knownPhotoCount == 2 && result.unresolvedPhotoCount == 3)
        let interval = try #require(result.interval)
        #expect(interval.start == date("2026-06-13T15:00:00Z"))
        #expect(interval.end == date("2026-06-26T14:59:59Z"))
        #expect(photos[2].metadata.timezoneOffset == nil)
    }

    @Test func latestCorrectionAndExplicitReversalDetermineTheProposal() throws {
        let p = photo("2026:06:14 23:15:30", offset: nil)
        let correction = ClockRevision(id: UUID(), photoID: p.id, parameters: ClockParameters(timeZoneID: "Pacific/Palau", offsetSeconds: 86400), createdAt: date("2026-07-07T00:00:00Z"), reason: "Synthetic correction", supersedesID: nil)
        let resolved = RecallPeriodProposal.make(photos: [p], temporal: temporal(clocks: [correction]), timeZone: homeZone)
        #expect(resolved.interval?.start == date("2026-06-14T15:00:00Z"))
        let reversal = ClockRevision(id: UUID(), photoID: p.id, parameters: nil, createdAt: date("2026-07-08T00:00:00Z"), reason: "Synthetic reversal", supersedesID: correction.id)
        let unknown = RecallPeriodProposal.make(photos: [p], temporal: temporal(clocks: [correction, reversal]), timeZone: homeZone)
        #expect(unknown.interval == nil && unknown.basis == .noKnownTimes && unknown.unresolvedPhotoCount == 1)
    }

    @Test func displayZoneAndDSTUseCalendarDaysWithoutResolvingUnknownCameraTime() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let p = photo("2026:03:08 12:00:00", offset: "-04:00")
        let result = RecallPeriodProposal.make(photos: [p], temporal: temporal(), timeZone: zone)
        let interval = try #require(result.interval)
        #expect(interval.start == date("2026-03-08T05:00:00Z"))
        #expect(interval.end == date("2026-03-09T03:59:59Z"))
        #expect(interval.duration == 23 * 3600 - 1)
        let laterAtHome = RecallPeriodProposal.make(photos: [p], temporal: temporal(), timeZone: homeZone)
        #expect(laterAtHome.interval?.start == date("2026-03-08T15:00:00Z"))
        let nonexistent = photo("2026:03:08 02:30:00", offset: nil)
        let clock = ClockRevision(id: UUID(), photoID: nonexistent.id, parameters: ClockParameters(timeZoneID: zone.identifier), createdAt: Date(), reason: "Synthetic DST gap", supersedesID: nil)
        let rejected = RecallPeriodProposal.make(photos: [nonexistent], temporal: temporal(clocks: [clock]), timeZone: zone)
        #expect(rejected.interval == nil && rejected.unresolvedPhotoCount == 1)
    }

    @Test func timedEvidenceKeepsExactEndpointsAndTakesPriorityRegardlessOfInputOrder() throws {
        func point(_ t: Date) throws -> TrackObservation {
            TrackObservation(sourceID: UUID(), segmentID: "generated", timestamp: t, coordinate: try GeoCoordinate(latitude: 1, longitude: 2), accuracyMeters: nil, origin: .recordedTrack, sourcePath: "generated")
        }
        let first = date("2026-06-15T01:02:03Z"), last = date("2026-06-16T04:05:06Z")
        let points = try [point(last), point(Date(timeIntervalSince1970: .nan)), point(first)]
        let result = RecallPeriodProposal.make(photos: [photo("2026:06:15 12:00:00")], temporal: temporal(points: points), timeZone: homeZone)
        #expect(result.basis == .locationEvidence && result.interval == DateInterval(start: first, end: last))
    }

    @Test func locationRecordsFromAnotherTripYearsAwayDoNotSetThisTripsPeriod() throws {
        let other = try [date("2026-06-15T01:02:03Z"), date("2026-06-16T04:05:06Z")].map {
            TrackObservation(sourceID: UUID(), segmentID: "generated", timestamp: $0, coordinate: try GeoCoordinate(latitude: 1, longitude: 2), accuracyMeters: nil, origin: .recordedTrack, sourcePath: "generated")
        }
        let result = RecallPeriodProposal.make(photos: [photo("2019:02:03 12:00:00"), photo("2019:02:07 09:00:00")], temporal: temporal(points: other), timeZone: homeZone)
        #expect(result.basis == .photoClocks)
        #expect(result.interval?.start == date("2019-02-02T15:00:00Z"))
    }

    @Test func missingOrOverlongInputsRequireManualDatesRatherThanSilentTruncation() throws {
        #expect(RecallPeriodProposal.make(photos: [], temporal: temporal(), timeZone: homeZone).basis == .noKnownTimes)
        let result = RecallPeriodProposal.make(photos: [photo("2000:01:01 00:00:00"), photo("2026:06:26 12:00:00")], temporal: temporal(), timeZone: homeZone)
        #expect(result.basis == .rangeTooWide && result.interval == nil && result.knownPhotoCount == 2)
    }
    @Test func catalogProposalIsReadOnlyAndSurvivesReopenWithoutOriginalWrites() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let first = try fixture.photo("known.jpg", includeGPS: false)
        _ = try fixture.photo("unknown.jpg", includeGPS: false, includeUTCOffset: false)
        let library = try LibrarySession.create(at: fixture.library, title: "Generated period")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let initial = try await library.snapshot()
        let unknown = try #require(initial.photos.first { $0.metadata.timezoneOffset == nil })
        _ = try await library.correctClock(photoIDs: [unknown.id], parameters: ClockParameters(timeZoneID: "Pacific/Palau", offsetSeconds: 12 * 86400), reason: "Generated final day")
        let before = try await library.snapshot(), hash = try FileDigest.sha256(of: first)
        let proposal = RecallPeriodProposal.make(photos: before.photos, temporal: before.temporal, timeZone: homeZone)
        #expect(proposal.interval?.start == date("2026-06-13T15:00:00Z") && proposal.interval?.end == date("2026-06-26T14:59:59Z"))
        let after = try await LibrarySession.open(at: fixture.library).snapshot()
        #expect(after.photos == before.photos && after.temporal.clockRevisions == before.temporal.clockRevisions)
        #expect(after.trips.revisions.isEmpty && after.temporal.locationRevisions.isEmpty)
        #expect(RecallPeriodProposal.make(photos: after.photos, temporal: after.temporal, timeZone: homeZone) == proposal)
        #expect(try FileDigest.sha256(of: first) == hash)
        #expect(after.photos.first { $0.id == unknown.id }?.metadata.timezoneOffset == nil)
    }

    @Test func photosOfSeveralTripsProposeTheLatestJourneyWithOnlyItsPhotos() throws {
        let spring = [photo("2025:04:01 10:00:00"), photo("2025:04:02 18:00:00")]
        // A day and a half without photos stays inside one trip; the next photo is part of it.
        let summer = [photo("2026:06:14 09:00:00"), photo("2026:06:15 20:00:00"), photo("2026:06:17 08:00:00")]
        let result = RecallPeriodProposal.propose(photos: summer + spring, temporal: temporal(), fallbackTimeZone: homeZone)
        #expect(result.photoIDs == Set(summer.map(\.id)) && result.knownPhotoCount == 3)
        #expect(result.interval?.start == date("2026-06-13T15:00:00Z") && result.interval?.end == date("2026-06-17T14:59:59Z"))
        let earlier = RecallPeriodProposal.propose(photos: summer + spring, temporal: temporal(), around: spring[1].id, fallbackTimeZone: homeZone)
        #expect(earlier.photoIDs == Set(spring.map(\.id)))
        #expect(earlier.interval?.start == date("2025-03-31T15:00:00Z") && earlier.interval?.end == date("2025-04-02T14:59:59Z"))
    }

    @Test func tripsSplitOnlyAtAPauseLongerThanTwoDays() {
        let near = [photo("2026:06:06 08:00:00"), photo("2026:06:08 08:00:00")]
        #expect(RecallPeriodProposal.candidates(near, clocks: [:]).count == 1)
        let apart = [photo("2026:06:06 08:00:00"), photo("2026:06:08 08:00:01")]
        #expect(RecallPeriodProposal.candidates(apart, clocks: [:]).map(\.count) == [1, 1])
        // A clock with no recorded zone still places its photo among the others.
        let mixed = [photo("2026:06:06 08:00:00"), photo("2026:06:07 09:00:00", offset: nil), photo("2026:06:08 10:00:00"), photo(nil)]
        #expect(RecallPeriodProposal.candidates(mixed, clocks: [:]).map(\.count) == [3])
    }

    @Test func aPhotoWithoutTimeJoinsOnlyWhenItsFolderBelongsToTheProposedTrip() {
        let shared = UUID(), own = UUID()
        let older = filed("2025:04:01 10:00:00", in: shared)
        let latest = [filed("2026:06:14 09:00:00", in: shared), filed("2026:06:15 09:00:00", in: own)]
        let ownUntimed = filed(nil, in: own), sharedUntimed = filed(nil, in: shared)
        let result = RecallPeriodProposal.propose(photos: [older, ownUntimed, sharedUntimed] + latest, temporal: temporal(), fallbackTimeZone: homeZone)
        #expect(result.photoIDs == Set(latest.map(\.id) + [ownUntimed.id]) && result.unresolvedPhotoCount == 1)
    }

    @Test func theProposalReadsDaysWhereThePhotosWereTakenNotOnTheMac() throws {
        // Made at home after a trip abroad: positions name the zone, and offsets of the
        // same summer moments agree with it.
        let abroad = [placed("2026:05:06 23:30:00", offset: "+02:00", at: 46.5, 2.5),
                      placed("2026:05:08 10:00:00", offset: "+02:00", at: 46.51, 2.49), photo("2026:05:07 12:00:00", offset: "+02:00")]
        let result = RecallPeriodProposal.propose(photos: abroad, temporal: temporal(), fallbackTimeZone: homeZone)
        #expect(result.timeZoneID == "Europe/Paris")
        #expect(result.interval?.start == date("2026-05-05T22:00:00Z") && result.interval?.end == date("2026-05-08T21:59:59Z"))
        // Offsets alone are named after the Mac's zone when it had that offset then, else kept as an offset.
        let home = [photo("2026:06:14 09:00:00"), photo("2026:06:15 09:00:00")]
        #expect(RecallPeriodProposal.propose(photos: home, temporal: temporal(), fallbackTimeZone: homeZone).timeZoneID == "Pacific/Palau")
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        #expect(RecallPeriodProposal.propose(photos: home, temporal: temporal(), fallbackTimeZone: newYork).timeZoneID == "Etc/GMT-9")
    }

    @Test func aPlaceAcrossABorderFromItsNearestCityDoesNotOverruleTheRecordedOffset() {
        // A point just west of a time zone border, nearer a city on the other side (UTC+3 in May) than to
        // its own zone's city; a phone there records its own zone's +02:00.
        let nearBorder = [placed("2026:05:06 10:00:00", offset: "+02:00", at: 60.0, 16.0),
                     placed("2026:05:07 10:00:00", offset: "+02:00", at: 64.5, 23.0),
                     placed("2026:05:08 10:00:00", offset: "+02:00", at: 64.5, 23.0)]
        let result = RecallPeriodProposal.propose(photos: nearBorder, temporal: temporal(), fallbackTimeZone: homeZone)
        #expect(result.timeZoneID == "Europe/Stockholm")
        #expect(result.interval?.start == date("2026-05-05T22:00:00Z") && result.interval?.end == date("2026-05-08T21:59:59Z"))
    }

    @Test func aClockZoneAlreadyGivenToPhotosSetsTheZoneAndTheMacIsOnlyTheLastResort() throws {
        let unzoned = [photo("2026:05:10 09:00:00", offset: nil), photo("2026:05:11 21:00:00", offset: nil)]
        let clocks = unzoned.map { ClockRevision(id: UUID(), photoID: $0.id, parameters: ClockParameters(timeZoneID: "America/New_York"),
            createdAt: date("2026-06-01T00:00:00Z"), reason: "Synthetic zone", supersedesID: nil) }
        let result = RecallPeriodProposal.propose(photos: unzoned, temporal: temporal(clocks: clocks), fallbackTimeZone: homeZone)
        #expect(result.timeZoneID == "America/New_York" && result.knownPhotoCount == 2)
        #expect(result.interval?.start == date("2026-05-10T04:00:00Z") && result.interval?.end == date("2026-05-12T03:59:59Z"))
        let unknown = RecallPeriodProposal.propose(photos: unzoned, temporal: temporal(), fallbackTimeZone: homeZone)
        #expect(unknown.timeZoneID == "Pacific/Palau" && unknown.interval?.start == date("2026-05-09T15:00:00Z"))
    }

    @Test func photosWorkedThroughSideBySideGiveTheSameProposalAsOneAtATime() {
        // More photos than one run holds, so several runs are worked on together.
        let offsets: [String?] = ["+09:00", nil, "+02:00", "-05:00"]
        let photos = (0..<2_000).map { index -> PhotoRecord in
            let day = 1 + (index / 40) % 28, month = 1 + index / 1_120, hour = index % 24
            let wall = index % 37 == 0 ? nil : String(format: "2026:%02d:%02d %02d:%02d:00", month, day, hour, index % 60)
            guard let wall, index % 5 == 0 else { return photo(wall, offset: offsets[index % 4]) }
            return placed(wall, offset: offsets[index % 4], at: 10 + Double(index % 9), 20 - Double(index % 13) * 10)
        }
        let clocks = Dictionary(uniqueKeysWithValues: photos.enumerated().filter { $0.offset % 7 == 1 }.map { item in
            (item.element.id, ClockRevision(id: UUID(), photoID: item.element.id, parameters: ClockParameters(timeZoneID: "America/New_York"),
                createdAt: date("2026-12-01T00:00:00Z"), reason: "Synthetic zone", supersedesID: nil))
        })
        let snapshot = temporal(clocks: Array(clocks.values))
        #expect(RecallPeriodProposal.candidates(photos, clocks: clocks, width: 1) == RecallPeriodProposal.candidates(photos, clocks: clocks, width: 4))
        #expect(RecallPeriodProposal.timeZone(for: photos, clocks: clocks, fallback: homeZone, width: 1)
            == RecallPeriodProposal.timeZone(for: photos, clocks: clocks, fallback: homeZone, width: 4))
        #expect(RecallPeriodProposal.make(photos: photos, temporal: snapshot, timeZone: homeZone, width: 1)
            == RecallPeriodProposal.make(photos: photos, temporal: snapshot, timeZone: homeZone, width: 4))
        // No photo with a known time: the wall clocks are read in the proposed zone instead.
        let unzoned = photos.map { photo($0.metadata.capturedAt, offset: nil) }
        #expect(RecallPeriodProposal.make(photos: unzoned, temporal: temporal(), timeZone: homeZone, width: 1)
            == RecallPeriodProposal.make(photos: unzoned, temporal: temporal(), timeZone: homeZone, width: 4))
        #expect(RecallPeriodProposal.make(photos: unzoned, temporal: temporal(), timeZone: homeZone, width: 4).knownPhotoCount > 0)
    }
}
