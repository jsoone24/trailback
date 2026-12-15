import Foundation
import Testing
@testable import JourneyCore

/// Deleting a trip and taking a photo folder out of the library: a copy first, one transaction, and the
/// original photo files never touched.
struct LibraryRemovalTests {
    private func makeTrip(_ library: LibrarySession, _ title: String, photoIDs: [UUID]) async throws -> TripRevision {
        try await library.saveTrip(title: title, start: TripTests.start, end: TripTests.start.addingTimeInterval(86400),
            timeZoneID: "UTC", photoIDs: photoIDs, evidenceSourceIDs: [])
    }

    /// A day record with the owner's own note beside the photos.
    private func writtenDay(_ library: LibrarySession, tripID: UUID) async throws -> JournalWorkspace {
        let started = try await library.startJournalDay(tripID: tripID, day: "2026-06-14")
        let ids = started.revision.photoIDs
        let notebook = try JournalNotebook(cells: [.init(kind: .photoGroup, title: "내 묶음", photoIDs: ids, coverPhotoID: ids.first),
            .init(kind: .note, text: "남길 메모")])
        _ = try await library.saveJournalNotebook(journalID: started.day.id, expectedRevisionID: started.revision.id, title: "하루", notebook: notebook)
        return try await library.journalWorkspace(journalID: started.day.id)
    }

    @Test func aDeletedTripLeavesTheListAndStaysDeletedAfterReopenWhileItsPhotosAndWritingStay() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("A.jpg"); _ = try f.photo("B.jpg")
        let library = try LibrarySession.create(at: f.library, title: "Removal")
        _ = try await library.reference(folder: f.source, minimumAge: 0)
        let ids = try await library.snapshot().photos.map(\.id)
        let doomed = try await makeTrip(library, "지울 여행", photoIDs: ids)
        let kept = try await makeTrip(library, "남길 여행", photoIDs: [ids[0]])
        let day = try await writtenDay(library, tripID: doomed.trip.id)

        let copy = try await library.deleteTrip(tripID: doomed.trip.id)
        #expect(FileManager.default.fileExists(atPath: copy.path))
        #expect(ArchiveSnapshots.removalCopies(in: library.snapshotsURL).map(\.url.lastPathComponent) == [copy.lastPathComponent])
        let after = try await library.snapshot()
        #expect(after.trips.trips.map(\.trip.id) == [kept.trip.id] && after.photos.count == 2)
        // The fast reads that skip history agree with the full one.
        #expect(try await library.currentTrips().map(\.trip.id) == [kept.trip.id])
        #expect(try await library.currentTrip(id: doomed.trip.id) == nil)
        await #expect(throws: LibraryError.self) { try await library.tripWorkspace(tripID: doomed.trip.id) }
        await #expect(throws: LibraryError.self) { try await library.deleteTrip(tripID: doomed.trip.id) }
        await #expect(throws: LibraryError.self) {
            try await library.saveTrip(id: doomed.trip.id, title: "되살리기", start: TripTests.start, end: TripTests.start, timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        }

        let reopened = try LibrarySession.open(at: f.library)
        let snapshot = try await reopened.snapshot()
        #expect(snapshot.trips.trips.map(\.trip.id) == [kept.trip.id] && snapshot.photos.count == 2 && snapshot.unreadableRecordCount == 0)
        // The trip's last revision keeps it as it was, and the owner's writing is still in the library.
        let last = try #require(snapshot.trips.revisions.last { $0.trip.id == doomed.trip.id })
        #expect(last.removedAt != nil && last.supersedesID == doomed.id && last.trip == doomed.trip)
        let journals = try await reopened.journalSnapshot()
        #expect(journals.revision(for: day.day.id)?.cells?.contains { $0.text == "남길 메모" } == true)
        // The copy still holds the trip.
        let restored = try await openCopy(copy, of: f)
        #expect(try await restored.snapshot().trips.trips.map(\.trip.id).contains(doomed.trip.id))
    }

    @Test func aRemovedFolderLeavesTheLibraryTripsAndDayRecordsWithItsOriginalsUntouched() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("A1.jpg"); _ = try f.photo("A2.jpg")
        let other = f.root.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let original = other.appendingPathComponent("B1.jpg")
        try FileManager.default.moveItem(at: try f.photo("B1.jpg"), to: original)
        let library = try LibrarySession.create(at: f.library, title: "Removal")
        _ = try await library.reference(folder: f.source, minimumAge: 0)
        _ = try await library.reference(folder: other, minimumAge: 0)
        let before = try await library.snapshot()
        let folder = try #require(before.sources.first { $0.record.name == "Other" })
        let leaving = try #require(before.photos.first { $0.sourceID == folder.id })
        let staying = before.photos.filter { $0.sourceID != folder.id }
        #expect(before.photos.count == 3 && staying.count == 2)
        let trip = try await makeTrip(library, "여행", photoIDs: before.photos.map(\.id))
        let untouched = try await makeTrip(library, "다른 여행", photoIDs: staying.map(\.id))
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let day = try await writtenDay(library, tripID: trip.trip.id)
        #expect(day.revision.photoIDs.contains(leaving.id))
        let bytes = try Data(contentsOf: original)
        let attributes = try FileManager.default.attributesOfItem(atPath: original.path)
        let thumbnails = f.library.appendingPathComponent("Thumbnails")
        #expect(FileManager.default.fileExists(atPath: thumbnails.appendingPathComponent("\(leaving.id.uuidString).jpg").path))

        let result = try await library.removeSource(sourceID: folder.id)
        #expect(result.removedPhotoCount == 1 && result.changedTripIDs == [trip.trip.id] && result.journalRemovals.count == 1)
        #expect(FileManager.default.fileExists(atPath: result.copy.path))
        // The original is where it was, byte for byte, with its dates.
        #expect(try Data(contentsOf: original) == bytes)
        #expect(try FileManager.default.attributesOfItem(atPath: original.path)[.modificationDate] as? Date == attributes[.modificationDate] as? Date)
        // Only the folder's own previews are gone.
        #expect(!FileManager.default.fileExists(atPath: thumbnails.appendingPathComponent("\(leaving.id.uuidString).jpg").path))
        #expect(staying.allSatisfy { FileManager.default.fileExists(atPath: thumbnails.appendingPathComponent("\($0.id.uuidString).jpg").path) })

        func check(_ library: LibrarySession) async throws {
            let snapshot = try await library.snapshot()
            #expect(snapshot.sources.map(\.id) == [staying[0].sourceID])
            #expect(Set(snapshot.photos.map(\.id)) == Set(staying.map(\.id)) && snapshot.unreadableRecordCount == 0)
            let trips = Dictionary(uniqueKeysWithValues: snapshot.trips.trips.map { ($0.trip.id, $0) })
            #expect(Set(trips[trip.trip.id]?.trip.photoIDs ?? []) == Set(staying.map(\.id)))
            #expect(trips[untouched.trip.id]?.id == untouched.id)
            let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
            #expect(Set(workspace.photos.map(\.id)) == Set(staying.map(\.id)))
            let record = try await library.journalWorkspace(journalID: day.day.id).revision
            #expect(!record.photoIDs.contains(leaving.id) && record.cells?.contains { $0.text == "남길 메모" } == true)
            #expect(record.cells?.allSatisfy { !$0.photoIDs.contains(leaving.id) } == true)
        }
        try await check(library)
        // The route is worked out again without the photo.
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        #expect(try await library.tripWorkspace(tripID: trip.trip.id).isAnalysisStale == false)
        await #expect(throws: LibraryError.self) { try await library.removeSource(sourceID: folder.id) }

        let reopened = try LibrarySession.open(at: f.library)
        try await check(reopened)
        // The copy made before still holds the folder and its photo.
        let restored = try await openCopy(result.copy, of: f)
        let copied = try await restored.snapshot()
        #expect(copied.photos.count == 3 && copied.sources.contains { $0.id == folder.id })
        // The folder can be added again: its photo comes back as a new photo.
        let again = try await reopened.reference(folder: other, minimumAge: 0)
        let readded = try await reopened.snapshot().photos.count
        #expect(again.addedPhotoIDs.count == 1 && readded == 3)
        #expect(try Data(contentsOf: original) == bytes)
    }

    @Test func aRemovedFolderTakesItsPhotosSceneReadingsAndUnansweredRequestsAlong() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("A.jpg")
        let other = f.root.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: try f.photo("B.jpg"), to: other.appendingPathComponent("B.jpg"))
        let library = try LibrarySession.create(at: f.library, title: "Removal")
        _ = try await library.reference(folder: f.source, minimumAge: 0)
        _ = try await library.reference(folder: other, minimumAge: 0)
        let photos = try await library.snapshot().photos
        let folder = try #require(try await library.snapshot().sources.first { $0.record.name == "Other" })
        let leaving = try #require(photos.first { $0.sourceID == folder.id }).id
        let staying = try #require(photos.first { $0.sourceID != folder.id }).id
        for id in [leaving, staying] {
            try await library.recordPhotoScene(photoID: id, setting: "street", model: "fixture")
            try await library.recordAIRequestOutcome(photoID: id, feature: .sceneReading, status: .resultUnconfirmed, rawText: "", model: "fixture")
        }
        #expect(Set(try await library.aiRequestOutcomes(feature: .sceneReading).map(\.photoID)) == [leaving, staying])

        _ = try await library.removeSource(sourceID: folder.id)
        let reopened = try LibrarySession.open(at: f.library)
        #expect(try await reopened.aiRequestOutcomes(feature: .sceneReading).map(\.photoID) == [staying])
        #expect(Array(try await reopened.photoScenes().keys) == [staying])
    }

    @Test func theCopyMadeBeforeARemovalOutlastsTheAutomaticCopiesForTwoWeeks() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("A.jpg")
        let library = try LibrarySession.create(at: f.library, title: "Removal copies")
        await library.setKeepsAutomaticCopies(true)
        _ = try await library.reference(folder: f.source, minimumAge: 0)
        let photo = try #require(try await library.snapshot().photos.first)
        let first = try await makeTrip(library, "첫 여행", photoIDs: [photo.id])
        let second = try await makeTrip(library, "둘째 여행", photoIDs: [photo.id])
        let start = Date()
        let copy = try await library.deleteTrip(tripID: first.trip.id, now: start)
        #expect(copy.lastPathComponent == ArchiveSnapshots.removalName(at: start))
        // Automatic copies the same day, before the analyses and the daily one, do not push it out.
        for pass in 1...5 {
            #expect(await library.snapshotBeforeAutomaticRewrite("pass", now: start.addingTimeInterval(Double(pass) * 1_900)) != nil)
        }
        #expect(ArchiveSnapshots.copies(in: library.snapshotsURL).count == 2)
        #expect(FileManager.default.fileExists(atPath: copy.path))
        // Thirteen days on it is still there; a later removal adds its own copy beside it.
        #expect(await library.takeDailySnapshotIfDue(now: start.addingTimeInterval(13 * 86_400)) != nil)
        #expect(FileManager.default.fileExists(atPath: copy.path))
        let later = try await library.deleteTrip(tripID: second.trip.id, now: start.addingTimeInterval(13 * 86_400 + 60))
        #expect(ArchiveSnapshots.removalCopies(in: library.snapshotsURL).map(\.url) == [copy, later])
        // Past fourteen days the older one goes; the newest copy before a removal stays however old.
        #expect(await library.takeDailySnapshotIfDue(now: start.addingTimeInterval(15 * 86_400)) != nil)
        #expect(ArchiveSnapshots.removalCopies(in: library.snapshotsURL).map(\.url) == [later])
        #expect(await library.takeDailySnapshotIfDue(now: start.addingTimeInterval(60 * 86_400)) != nil)
        #expect(ArchiveSnapshots.removalCopies(in: library.snapshotsURL).map(\.url) == [later])
    }

    @Test func withoutACopyNeitherRemovalChangesAnything() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("A.jpg")
        let library = try LibrarySession.create(at: f.library, title: "Removal")
        _ = try await library.reference(folder: f.source, minimumAge: 0)
        let before = try await library.snapshot()
        let photo = try #require(before.photos.first)
        let trip = try await makeTrip(library, "여행", photoIDs: [photo.id])
        // A file where the copies folder goes: no copy can be written.
        try? FileManager.default.removeItem(at: library.snapshotsURL)
        try Data("not a folder".utf8).write(to: library.snapshotsURL)

        await #expect(throws: LibraryError.self) { try await library.deleteTrip(tripID: trip.trip.id) }
        await #expect(throws: LibraryError.self) { try await library.removeSource(sourceID: photo.sourceID) }
        let after = try await library.snapshot()
        #expect(after.trips.trips.map(\.id) == [trip.id])
        #expect(after.photos.map(\.id) == [photo.id] && after.sources.map(\.id) == before.sources.map(\.id))
        #expect(FileManager.default.fileExists(atPath: f.library.appendingPathComponent("Thumbnails/\(photo.id.uuidString).jpg").path))
    }

    /// Opens an automatic copy as a library of its own, next to the fixture.
    private func openCopy(_ copy: URL, of f: ArchiveFixture) async throws -> LibrarySession {
        let folder = f.root.appendingPathComponent("Restored.journeylibrary")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: f.library.appendingPathComponent("Library.json"), to: folder.appendingPathComponent("Library.json"))
        try FileManager.default.copyItem(at: copy, to: folder.appendingPathComponent("Archive.sqlite"))
        return try LibrarySession.open(at: folder)
    }
}
