import Foundation
import Testing
@testable import JourneyCore

/// The owner's joins and cuts of a trip's moves: anchored on photos, appended as revisions, and kept over
/// every new reading of the trip. Synthetic photos only.
struct RecallMoveJoinTests {
    struct Library {
        let session: LibrarySession
        let tripID: UUID
        let photos: [TripPhotoMoment]
        let fixture: ArchiveFixture
    }
    /// Four photos five minutes apart, a little further east each time.
    func library() async throws -> Library {
        let f = try ArchiveFixture()
        for (index, minute) in [0, 5, 10, 15].enumerated() {
            _ = try f.photo("p\(index).jpg", wallTime: String(format: "2026:06:14 10:%02d:00", minute), longitudeEast: 1 + Double(index) * 0.01)
        }
        let session = try LibrarySession.create(at: f.library, title: "Joined moves")
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let records = try await session.snapshot().photos
        let trip = try await session.saveTrip(title: "Travel", start: Date(timeIntervalSince1970: 1_781_308_800),
            end: Date(timeIntervalSince1970: 1_781_568_000), timeZoneID: "UTC", photoIDs: records.map(\.id), evidenceSourceIDs: [])
        _ = try await session.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections)
        let workspace = try await session.tripWorkspace(tripID: trip.trip.id)
        let photos = workspace.photos.filter { $0.time != nil }.sorted { $0.time! < $1.time! }
        return Library(session: session, tripID: trip.trip.id, photos: photos, fixture: f)
    }

    @Test func savingTakingBackAndPuttingBackOnlyAppend() async throws {
        let l = try await library(); defer { l.fixture.clean() }
        let s = l.session, photos = l.photos
        #expect(photos.count == 4)
        let saved = try await s.saveRecallMoveJoin(tripID: l.tripID, kind: .join, start: photos[0].time!, end: photos[3].time!)
        // Anchored on the photos at its two ends, with their times.
        #expect(saved.startPhotoID == photos[0].photoID && saved.endPhotoID == photos[3].photoID && saved.takesPhotos == nil)
        var active = try await s.activeRecallMoveJoins(tripID: l.tripID)
        #expect(active.count == 1 && active[0].span == DateInterval(start: photos[0].time!, end: photos[3].time!))
        let retracted = try await s.retractRecallMoveJoin(chainID: saved.chainID)
        #expect(retracted.supersedesID == saved.id && retracted.isRetracted)
        #expect(try await s.activeRecallMoveJoins(tripID: l.tripID).isEmpty)
        // Taking it back twice writes nothing more.
        _ = try await s.retractRecallMoveJoin(chainID: saved.chainID)
        let restored = try await s.restoreRecallMoveJoin(chainID: saved.chainID)
        #expect(restored.supersedesID == retracted.id && !restored.isRetracted && restored.chainID == saved.chainID)
        active = try await s.activeRecallMoveJoins(tripID: l.tripID)
        #expect(active.map(\.join.id) == [restored.id])
        #expect(try await s.recallMoveJoinHistory(tripID: l.tripID).count == 3)
        // A join that takes in the photos beside its moves keeps saying so in every revision.
        let taking = try await s.saveRecallMoveJoin(tripID: l.tripID, kind: .join, start: photos[0].time!, end: photos[1].time!, takesPhotos: true)
        #expect(taking.takesPhotos == true)
        #expect(try await s.retractRecallMoveJoin(chainID: taking.chainID).takesPhotos == true)
    }

    @Test func aCutAtOnePhotoAndTheNewestWordComesLast() async throws {
        let l = try await library(); defer { l.fixture.clean() }
        let s = l.session, photos = l.photos
        let join = try await s.saveRecallMoveJoin(tripID: l.tripID, kind: .join, start: photos[0].time!, end: photos[3].time!)
        let cut = try await s.saveRecallMoveJoin(tripID: l.tripID, kind: .apart, start: photos[2].time!, end: photos[2].time!)
        #expect(cut.startPhotoID == photos[2].photoID && cut.endPhotoID == photos[2].photoID)
        var active = try await s.activeRecallMoveJoins(tripID: l.tripID)
        #expect(active.map(\.join.chainID) == [join.chainID, cut.chainID])
        #expect(active[1].span == DateInterval(start: photos[2].time!, end: photos[2].time!))
        // The join taken back and put back is newer than the cut.
        _ = try await s.retractRecallMoveJoin(chainID: join.chainID)
        _ = try await s.restoreRecallMoveJoin(chainID: join.chainID)
        active = try await s.activeRecallMoveJoins(tripID: l.tripID)
        #expect(active.map(\.join.chainID) == [cut.chainID, join.chainID])
    }

    @Test func aJoinOutlivesANewReadingOfTheTrip() async throws {
        let l = try await library(); defer { l.fixture.clean() }
        let s = l.session, photos = l.photos
        let before = try await s.tripWorkspace(tripID: l.tripID).analysis?.movements.map(\.id) ?? []
        let join = try await s.saveRecallMoveJoin(tripID: l.tripID, kind: .join, start: photos[1].time!, end: photos[3].time!)
        // The trip changes outside the join (its first photo taken out) and is read again.
        let trip = try await s.tripWorkspace(tripID: l.tripID).revision.trip
        _ = try await s.saveTrip(id: trip.id, title: trip.title, start: trip.start, end: trip.end, timeZoneID: trip.timeZoneID,
            photoIDs: trip.photoIDs.filter { $0 != photos[0].photoID }, evidenceSourceIDs: [])
        _ = try await s.analyzeTrip(tripID: l.tripID, photoEvidence: .exifGPSAndCorrections)
        let after = try await s.tripWorkspace(tripID: l.tripID).analysis?.movements.map(\.id) ?? []
        // The moves are read anew, with ids of their own; the join is kept by its photos.
        #expect(!before.isEmpty && !after.isEmpty && Set(before).isDisjoint(with: after))
        let active = try await s.activeRecallMoveJoins(tripID: l.tripID)
        #expect(active.map(\.join.id) == [join.id] && active[0].span == DateInterval(start: photos[1].time!, end: photos[3].time!))
    }

    @Test func aPhotoThatLeftTheTripLeavesItsTimeKept() async throws {
        let l = try await library(); defer { l.fixture.clean() }
        let s = l.session, photos = l.photos
        _ = try await s.saveRecallMoveJoin(tripID: l.tripID, kind: .join, start: photos[0].time!, end: photos[3].time!)
        let trip = try await s.tripWorkspace(tripID: l.tripID).revision.trip
        _ = try await s.saveTrip(id: trip.id, title: trip.title, start: trip.start, end: trip.end, timeZoneID: trip.timeZoneID,
            photoIDs: trip.photoIDs.filter { $0 != photos[3].photoID }, evidenceSourceIDs: [])
        let active = try await s.activeRecallMoveJoins(tripID: l.tripID)
        #expect(active.count == 1 && active[0].span == DateInterval(start: photos[0].time!, end: photos[3].time!))
    }

    @Test func aSpanFollowsItsPhotosClocks() throws {
        let start = Date(timeIntervalSince1970: 1_781_431_200), first = UUID(), last = UUID()
        let join = RecallMoveJoin(tripID: UUID(), kind: .join, startPhotoID: first, endPhotoID: last, startTime: start, endTime: start + 600)
        // The owner moved the end photo's clock on by a minute: the span ends with it.
        #expect(RecallMoveJoin.active([join], photoTimes: [first: start, last: start + 660]).first?.span == DateInterval(start: start, end: start + 660))
        // Its photos now read backwards: the times kept with it stand.
        #expect(RecallMoveJoin.active([join], photoTimes: [first: start + 900, last: start + 660]).first?.span == DateInterval(start: start, end: start + 600))
        // An empty join is refused; a cut at one time is not.
        #expect(throws: LibraryError.self) {
            try RecallMoveJoin(tripID: UUID(), kind: .join, startPhotoID: first, endPhotoID: first, startTime: start, endTime: start).validate()
        }
        try RecallMoveJoin(tripID: UUID(), kind: .apart, startPhotoID: first, endPhotoID: first, startTime: start, endTime: start).validate()
    }

    @Test func aJoinBetweenPhotosKeepsTheSpanAskedFor() async throws {
        let l = try await library(); defer { l.fixture.clean() }
        let s = l.session, photos = l.photos
        // Two lines that leave a minute after the second photo and arrive a minute before the third: anchored
        // on those photos, the span is the lines' own, not the photos'.
        let start = photos[1].time! + 60, end = photos[2].time! - 60
        let join = try await s.saveRecallMoveJoin(tripID: l.tripID, kind: .join, start: start, end: end)
        #expect(join.startPhotoID == photos[1].photoID && join.endPhotoID == photos[2].photoID)
        #expect(try await s.activeRecallMoveJoins(tripID: l.tripID).first?.span == DateInterval(start: start, end: end))
        // A cut over a line between photos covers that line alone.
        let cut = try await s.saveRecallMoveJoin(tripID: l.tripID, kind: .apart, start: photos[2].time! + 30, end: photos[2].time! + 90)
        let active = try await s.activeRecallMoveJoins(tripID: l.tripID)
        #expect(active.first { $0.join.chainID == cut.chainID }?.span == DateInterval(start: photos[2].time! + 30, end: photos[2].time! + 90))
    }

    @Test func aSpanBetweenPhotosFollowsTheirClocks() throws {
        let start = Date(timeIntervalSince1970: 1_781_431_200)
        let timed = (0..<3).map { (id: UUID(), time: start + Double($0) * 600) }
        let join = try #require(RecallMoveJoin.anchored(tripID: UUID(), kind: .join, timed: timed, start: start + 60, end: start + 1_140))
        #expect(join.startPhotoID == timed[0].id && join.endPhotoID == timed[2].id)
        #expect(RecallMoveJoin.active([join], photoTimes: [timed[0].id: timed[0].time, timed[2].id: timed[2].time]).first?.span
                == DateInterval(start: start + 60, end: start + 1_140))
        // The owner moved the end photo's clock on by a minute: the span ends a minute later too.
        #expect(RecallMoveJoin.active([join], photoTimes: [timed[0].id: timed[0].time, timed[2].id: timed[2].time + 60]).first?.span
                == DateInterval(start: start + 60, end: start + 1_200))
        // A photo that left the trip leaves the span kept with it.
        #expect(RecallMoveJoin.active([join], photoTimes: [:]).first?.span == DateInterval(start: start + 60, end: start + 1_140))
        // A word saved before the offsets were kept reads as before: from photo to photo.
        let old = RecallMoveJoin(tripID: UUID(), kind: .join, startPhotoID: timed[0].id, endPhotoID: timed[2].id, startTime: timed[0].time, endTime: timed[2].time)
        #expect(RecallMoveJoin.active([old], photoTimes: [:]).first?.span == DateInterval(start: start, end: start + 1_200))
    }

    @Test func anchorsAreThePhotosAtOrOutsideTheSpan() {
        let start = Date(timeIntervalSince1970: 1_781_431_200)
        let timed = (0..<4).map { (id: UUID(), time: start + Double($0) * 300) }
        // Between photos, the span takes the photo before its start and the one after its end.
        let anchors = RecallMoveJoin.anchors(timed, start: start + 100, end: start + 700)
        #expect(anchors?.start.id == timed[0].id && anchors?.end.id == timed[3].id)
        let cut = RecallMoveJoin.anchors(timed, start: start + 600, end: start + 600)
        #expect(cut?.start.id == timed[2].id && cut?.end.id == timed[2].id)
        #expect(RecallMoveJoin.anchors([], start: start, end: start + 1) == nil)
    }
}
