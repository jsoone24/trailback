import Foundation
import Testing
@testable import JourneyCore

struct TripPhotoAdditionTests {
    func setup(_ fixture: ArchiveFixture) async throws -> (LibrarySession, TripRevision, [String: PhotoRecord]) {
        _ = try fixture.photo("member.jpg", includeGPS: false)
        let library = try LibrarySession.create(at: fixture.library, title: "Photo membership")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let initial = try await library.snapshot()
        let member = try #require(initial.photos.first)
        let time = try #require(try CameraClock.resolve(member.metadata).corrected)
        let trip = try await library.saveTrip(title: "Generated travel", start: time.addingTimeInterval(-10), end: time.addingTimeInterval(10),
            timeZoneID: "Asia/Seoul", photoIDs: [member.id], evidenceSourceIDs: [])
        for name in ["new-a.jpg", "new-b.jpg", "outside.jpg"] { _ = try fixture.photo(name, includeGPS: false) }
        _ = try fixture.photo("unknown.jpg", includeMetadata: false)
        _ = try fixture.photo("no-offset.jpg", includeGPS: false, includeUTCOffset: false)
        _ = try await library.rescan(sourceID: member.sourceID, minimumAge: 0)
        let photos = Dictionary(uniqueKeysWithValues: try await library.snapshot().photos.map { ($0.relativePath, $0) })
        let outside = try #require(photos["outside.jpg"])
        let later = try #require(photos["new-b.jpg"])
        _ = try await library.correctClock(photoIDs: [outside.id], parameters: ClockParameters(offsetSeconds: 120), reason: "Generated outside interval")
        _ = try await library.correctClock(photoIDs: [later.id], parameters: ClockParameters(offsetSeconds: 10), reason: "Exact upper boundary")
        return (library, trip, photos)
    }

    @Test func previewUsesKnownCorrectedInstantsWithoutChangingExplicitTripMembers() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, photos) = try await setup(fixture)
        let preview = try await library.tripPhotoAdditions(tripID: trip.trip.id)
        let watcherPreview = try await library.tripPhotoAdditions(tripID: trip.trip.id, in: library.snapshot())
        #expect(watcherPreview.revision == preview.revision && watcherPreview.candidates == preview.candidates)
        #expect(preview.revision == trip)
        #expect(preview.candidates.map(\.photoID) == [photos["new-a.jpg"]?.id, photos["new-b.jpg"]?.id].compactMap { $0 })
        #expect(preview.candidates.last?.time == trip.trip.end)
        #expect(preview.candidates.last?.timeBasis == "Embedded offset plus user correction")
        #expect(try await library.tripWorkspace(tripID: trip.trip.id).photos.map(\.photoID) == trip.trip.photoIDs)
        #expect(try await library.snapshot().trips.revisions.count == 1)
        await #expect(throws: TripPhotoAdditionError.tripNotFound) { try await library.tripPhotoAdditions(tripID: UUID()) }
    }

    @Test func arrivedPhotosInsideThePeriodJoinTheOpenTripUnlessAnotherTripHoldsThem() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, photos) = try await setup(fixture)
        let a = try #require(photos["new-a.jpg"]), b = try #require(photos["new-b.jpg"]), outside = try #require(photos["outside.jpg"])
        _ = try await library.saveTrip(title: "Other", start: trip.trip.start, end: trip.trip.end, timeZoneID: "Asia/Seoul", photoIDs: [b.id], evidenceSourceIDs: [])
        #expect(try await library.joinArrivedPhotos([], toTrip: trip.trip.id) == nil)
        let saved = try #require(try await library.joinArrivedPhotos([a.id, b.id, outside.id], toTrip: trip.trip.id))
        #expect(Set(saved.trip.photoIDs) == Set(trip.trip.photoIDs + [a.id]))
        #expect(try await library.joinArrivedPhotos([a.id, outside.id], toTrip: trip.trip.id) == nil)
    }

    @Test func arrivalRefreshAppendsOnlyChosenGroupAfterExistingEditedBlocks() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, trip, photos) = try await setup(f)
        let original = try #require(trip.trip.photoIDs.first), a = try #require(photos["new-a.jpg"]), b = try #require(photos["new-b.jpg"])
        let day = try await library.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let authored = try JournalNotebook(cells: [.init(kind: .photoGroup, title: "Moved here by me", photoIDs: [original], coverPhotoID: original),
                                                   .init(kind: .note, text: "Keep my last paragraph")])
        let edited = try await library.saveJournalNotebook(journalID: day.day.id, expectedRevisionID: day.revision.id, title: "My day", notebook: authored)
        _ = try await library.setPhotoPlaceAnchor(photoID: a.id, expectedRevisionID: nil, placeName: "Pier cafe", coordinate: nil, radiusMeters: nil, reason: "My note")
        _ = try await library.addPhotosToTrip(tripID: trip.trip.id, expectedRevisionID: trip.id, photoIDs: [a.id, b.id])
        let preview = try await library.previewJournalSourceRefresh(journalID: day.day.id)
        let cafe = try #require(preview.arrivalGroups.first { $0.photoIDs == [a.id] })
        #expect(cafe.title == "Pier cafe" && Set(preview.arrivalGroups.flatMap(\.photoIDs)) == [a.id, b.id])
        let result = try await library.refreshJournalSources(journalID: day.day.id, expectedRevisionID: edited.id,
            expectedSourceSignature: preview.sourceSignature, adding: [cafe])
        let reopened = try LibrarySession.open(at: f.library)
        let saved = try await reopened.journalWorkspace(journalID: day.day.id).revision
        #expect(saved.id == result.id && saved.supersedesID == edited.id)
        let cells = try #require(saved.cells)
        #expect(Array(cells.dropLast()) == authored.cells && cells.last?.title == cafe.title && cells.last?.photoIDs == [a.id])
        #expect(saved.photoIDs == [original, a.id] && saved.sources.photos.contains { $0.id == b.id })
        let again = try await reopened.previewJournalSourceRefresh(journalID: day.day.id)
        #expect(again.arrivalGroups.isEmpty)
        do {
            _ = try await reopened.refreshJournalSources(journalID: day.day.id, expectedRevisionID: saved.id,
                expectedSourceSignature: again.sourceSignature, adding: [cafe])
            Issue.record("A group from an older preview was accepted twice")
        } catch JournalError.changed {}
    }

    @Test func selectedOnlyAppendPreservesHistoryPlanJournalAndOriginalsOnReopen() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, photos) = try await setup(fixture)
        let photo = try #require(photos["new-a.jpg"])
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id)
        let journal = try await library.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let savedJournal = try await library.saveJournalDay(journalID: journal.day.id, expectedRevisionID: journal.revision.id, title: "Kept journal",
            narrative: "Human memory stays unchanged", photoIDs: trip.trip.photoIDs, knowledgeIDs: [], visitIDs: [])
        let item = ItineraryItemDraft(day: "2026-06-14", kind: .place, title: "Kept plan", notes: "Preserve this note")
        let plan = try await library.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [item])
        let saved = try await library.addPhotosToTrip(tripID: trip.trip.id, expectedRevisionID: trip.id, photoIDs: [photo.id])
        #expect(saved.supersedesID == trip.id && saved.trip.id == trip.trip.id)
        #expect(saved.trip.title == trip.trip.title && saved.trip.start == trip.trip.start && saved.trip.end == trip.trip.end)
        #expect(saved.trip.timeZoneID == trip.trip.timeZoneID && saved.trip.evidenceSourceIDs == trip.trip.evidenceSourceIDs)
        #expect(Set(saved.trip.photoIDs) == Set(trip.trip.photoIDs + [photo.id]))
        let reopened = try LibrarySession.open(at: fixture.library)
        let workspace = try await reopened.tripWorkspace(tripID: trip.trip.id)
        #expect(workspace.revision == saved && workspace.analysis?.id == analysis.id && workspace.isAnalysisStale)
        let retainedJournal = try await reopened.journalWorkspace(journalID: journal.day.id)
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(retainedJournal.revision) == encoder.encode(savedJournal))
        #expect(retainedJournal.isSourceStale)
        let retainedPlan = try await reopened.itineraryWorkspace(tripID: trip.trip.id)
        #expect(retainedPlan.revision == plan && retainedPlan.isTripStale && !retainedPlan.requiresCalendarReview)
        _ = try await reopened.saveTrip(id: saved.trip.id, title: saved.trip.title, start: saved.trip.start, end: saved.trip.end.addingTimeInterval(1),
            timeZoneID: saved.trip.timeZoneID, photoIDs: saved.trip.photoIDs, evidenceSourceIDs: saved.trip.evidenceSourceIDs)
        #expect(try await reopened.itineraryWorkspace(tripID: trip.trip.id).requiresCalendarReview)
        #expect(try await reopened.snapshot().trips.revisions.contains(trip))
        #expect(try await reopened.tripPhotoAdditions(tripID: trip.trip.id).candidates.map(\.photoID) == [photos["new-b.jpg"]?.id].compactMap { $0 })
        for record in photos.values {
            #expect(try FileDigest.sha256(of: fixture.source.appendingPathComponent(record.relativePath)) == record.contentDigest)
        }
    }

    @Test func changedTripClockEmptyOrInvalidSelectionsCannotPartiallyWrite() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, photos) = try await setup(fixture)
        let candidate = try #require(photos["new-a.jpg"])
        let other = try LibrarySession.open(at: fixture.library)
        let changed = try await other.saveTrip(id: trip.trip.id, title: "Changed elsewhere", start: trip.trip.start, end: trip.trip.end,
            timeZoneID: trip.trip.timeZoneID, photoIDs: trip.trip.photoIDs, evidenceSourceIDs: trip.trip.evidenceSourceIDs)
        await #expect(throws: TripPhotoAdditionError.tripChanged) { try await library.addPhotosToTrip(tripID: trip.trip.id, expectedRevisionID: trip.id, photoIDs: [candidate.id]) }
        for ids: Set<UUID> in [[], [UUID()], Set(trip.trip.photoIDs), [try #require(photos["unknown.jpg"]).id], [try #require(photos["outside.jpg"]).id], [candidate.id, try #require(photos["outside.jpg"]).id]] {
            await #expect(throws: TripPhotoAdditionError.selectionChanged) { try await library.addPhotosToTrip(tripID: trip.trip.id, expectedRevisionID: changed.id, photoIDs: ids) }
        }
        _ = try await other.correctClock(photoIDs: [candidate.id], parameters: ClockParameters(offsetSeconds: 120), reason: "Changed after preview")
        await #expect(throws: TripPhotoAdditionError.selectionChanged) { try await library.addPhotosToTrip(tripID: trip.trip.id, expectedRevisionID: changed.id, photoIDs: [candidate.id]) }
        #expect(try await library.snapshot().trips.trips.first == changed)
        #expect(try await library.snapshot().trips.revisions.count == 2)
    }

    @Test func failedInsertRollsBackAndSameSelectionCanRecover() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, photos) = try await setup(fixture)
        let selected = try #require(photos["new-a.jpg"])
        let injection = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try injection.execute("CREATE TRIGGER reject_trip_addition BEFORE INSERT ON entities WHEN NEW.kind='tripRevision' BEGIN SELECT RAISE(ABORT,'generated write failure'); END")
        await #expect(throws: (any Error).self) { try await library.addPhotosToTrip(tripID: trip.trip.id, expectedRevisionID: trip.id, photoIDs: [selected.id]) }
        #expect(try await library.snapshot().trips.revisions == [trip])
        try injection.execute("DROP TRIGGER reject_trip_addition")
        let saved = try await library.addPhotosToTrip(tripID: trip.trip.id, expectedRevisionID: trip.id, photoIDs: [selected.id])
        #expect(saved.trip.photoIDs.count == 2)
    }
    @Test func missingTimezoneStaysUnqualifiedUntilAnExplicitClockCorrection() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, photos) = try await setup(fixture)
        let photo = try #require(photos["no-offset.jpg"])
        let file = fixture.source.appendingPathComponent(photo.relativePath)
        let before = try FileDigest.sha256(of: file)
        #expect(photo.metadata.capturedAt != nil && photo.metadata.timezoneOffset == nil && photo.metadata.latitude == nil)
        #expect(try await library.tripPhotoAdditions(tripID: trip.trip.id).candidates.contains { $0.photoID == photo.id } == false)
        _ = try await library.correctClock(photoIDs: [photo.id], parameters: ClockParameters(timeZoneID: "Asia/Seoul", offsetSeconds: -10), reason: "Explicit generated camera timezone")
        let preview = try await library.tripPhotoAdditions(tripID: trip.trip.id)
        let matched = try #require(preview.candidates.first { $0.photoID == photo.id })
        #expect(matched.time == trip.trip.start)
        #expect(try await library.snapshot().photos.first { $0.id == photo.id }?.metadata == photo.metadata)
        #expect(try FileDigest.sha256(of: file) == before)
    }

    @Test func competingWritersAndCancelledAppendDoNotLoseExistingMembership() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, photos) = try await setup(fixture)
        let a = try #require(photos["new-a.jpg"]), b = try #require(photos["new-b.jpg"])
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.addPhotosToTrip(tripID: trip.trip.id, expectedRevisionID: trip.id, photoIDs: [a.id])
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await library.snapshot().trips.revisions == [trip])
        let other = try LibrarySession.open(at: fixture.library)
        let first = Task { do { _ = try await library.addPhotosToTrip(tripID: trip.trip.id, expectedRevisionID: trip.id, photoIDs: [a.id]); return true } catch { return false } }
        let second = Task { do { _ = try await other.addPhotosToTrip(tripID: trip.trip.id, expectedRevisionID: trip.id, photoIDs: [b.id]); return true } catch { return false } }
        let results = await [first.value, second.value]
        #expect(results.filter { $0 }.count == 1)
        let snapshot = try await library.snapshot()
        #expect(snapshot.trips.revisions.count == 2)
        let current = try #require(snapshot.trips.trips.first)
        #expect(current.trip.photoIDs.count == 2 && Set(trip.trip.photoIDs).isSubset(of: Set(current.trip.photoIDs)))
    }

}
