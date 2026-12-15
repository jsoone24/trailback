import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// The trip screen while its route is worked out by itself, and the day strip after photos move days.
@Suite(.serialized) @MainActor struct TripFrameStoreTests {
    private struct Fixture { let store: ArchiveStore; let session: LibrarySession; let trip: TripRevision; let days: [TripRecallDay]; let root: URL }
    private func fixture(days count: Int) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-trip-frame-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "기록")
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "여행", start: start, end: start.addingTimeInterval(Double(count) * 86400 - 1), timeZoneID: "UTC",
            photoIDs: [], evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.navigation = "trips"
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        return Fixture(store: store, session: session, trip: trip, days: try TripRecallDay.days(for: trip.trip), root: root)
    }
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
    }

    @Test func writingSavesAndClosesWhileTheRouteIsWorkedOut() async throws {
        let f = try await fixture(days: 2)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        store.startInlineJournal(f.days[0], insert: .note, before: nil)
        // The draft opens before its notebook's timeline is read; the note goes in after that.
        try await waitUntil { store.journalEditorDraft?.notebookEditingCells.contains { $0.kind == .note } == true }
        let draft = try #require(store.inlineJournalDraft(for: f.days[0]))
        var cell = try #require(draft.notebookEditingCells.first { $0.kind == .note })
        cell.text = "바다"
        try draft.updateNotebookCell(cell, undoManager: nil)
        #expect(draft.isDirty)

        // Work that may change day records holds the save back.
        store.perform(blocksWindow: false) { try await Task.sleep(for: .milliseconds(150)) }
        #expect(store.journalSavesWait)
        try await waitUntil { !store.isBusy }

        // Working out the route leaves them alone: saving and closing goes ahead while it runs.
        store.perform(cancellable: true, blocksWindow: false, sparesJournals: true) { try await Task.sleep(for: .seconds(2)) }
        #expect(store.isBusy && !store.journalSavesWait)
        store.saveJournalEditor(close: true)
        try await waitUntil { store.journalEditorDraft == nil }
        #expect(store.isBusy && store.journalRecoveryDraft == nil && !store.showsJournalCloseConfirmation)
        let record = try #require(store.journalState?.days.first { $0.day == f.days[0].id })
        #expect(store.journalState?.revision(for: record.id)?.cells?.contains { $0.kind == .note && $0.text == "바다" } == true)
        store.cancel()
        try await waitUntil { !store.isBusy }
        #expect(!store.journalSavesWait)
    }

    @Test func aDayThePhotosWereMovedToCountsThemAndTheCountsAreMadeAgain() async throws {
        let f = try await fixture(days: 3)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        let start = f.trip.trip.start
        // Synthetic moments: two taken on day 3.
        let moments = [1.0, 50, 51].map { hours in
            TripPhotoMoment(photoID: UUID(), time: start.addingTimeInterval(hours * 3600), coordinate: nil, locationBasis: .unknown,
                clockRevisionID: nil, locationRevisionID: nil)
        }
        let workspace = TripWorkspace(revision: f.trip, analysis: nil, isAnalysisStale: false, observations: [], photos: moments,
            photoNeighborIDs: [:], intervals: [], isHistorical: false)
        store.tripWorkspace = workspace
        await store.loadItineraryDayPlacements(for: workspace)
        #expect(store.recallDayPhotoCounts(workspace, days: f.days) == [f.days[0].id: 1, f.days[1].id: 0, f.days[2].id: 2])
        let before = store.tripStatisticsKey(workspace)

        // The owner drops them on day 2: the strip counts them there at once, and the counts are made again.
        #expect(store.moveItineraryPhotos([moments[1].id, moments[2].id], to: f.days[1], undoManager: nil))
        #expect(store.recallDayPhotoCounts(workspace, days: f.days) == [f.days[0].id: 1, f.days[1].id: 2, f.days[2].id: 0])
        #expect(store.tripStatisticsKey(workspace) != before)
    }

    /// Photos no longer move days, so a photo put in another day before goes back by 원래 날로 되돌리기:
    /// one undo step, and the day strip counts it on its capture day again.
    @Test func aPhotoPutInAnotherDayGoesBackToItsOwnDayInOneUndoStep() async throws {
        let f = try await fixture(days: 2)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, undo = UndoManager()
        undo.groupsByEvent = false
        let start = f.trip.trip.start
        let moments = [1.0, 2].map { hours in
            TripPhotoMoment(photoID: UUID(), time: start.addingTimeInterval(hours * 3600), coordinate: nil, locationBasis: .unknown,
                clockRevisionID: nil, locationRevisionID: nil)
        }
        let workspace = TripWorkspace(revision: f.trip, analysis: nil, isAnalysisStale: false, observations: [], photos: moments,
            photoNeighborIDs: [:], intervals: [], isHistorical: false)
        store.tripWorkspace = workspace
        await store.loadItineraryDayPlacements(for: workspace)
        #expect(store.moveItineraryPhotos([moments[0].id], to: f.days[1], undoManager: nil))
        #expect(store.isPlacedInOtherDay(moments[0].id))
        // A photo on its own day has nothing to go back to.
        #expect(!store.returnToCaptureDay([moments[1].id], undoManager: undo))
        undo.beginUndoGrouping()
        #expect(store.returnToCaptureDay([moments[0].id, moments[1].id], undoManager: undo))
        undo.endUndoGrouping()
        #expect(!store.isPlacedInOtherDay(moments[0].id) && undo.undoActionName == "원래 날로 되돌리기")
        #expect(store.recallDayPhotoCounts(workspace, days: f.days) == [f.days[0].id: 2, f.days[1].id: 0])
        undo.undo()
        #expect(store.isPlacedInOtherDay(moments[0].id))
        #expect(store.recallDayPhotoCounts(workspace, days: f.days) == [f.days[0].id: 1, f.days[1].id: 1])
        try await Task.sleep(for: .milliseconds(200))
    }

    /// Each map change asks for the trip's time zone days again; the same evidence waits for the work
    /// already under way instead of starting it over, and other evidence stops it and starts its own.
    @Test func timeZoneDaysAreWorkedOutOnceForTheSameEvidence() async throws {
        let f = try await fixture(days: 2)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, workspace = try #require(store.tripWorkspace)
        let first = store.recallChronologyTask(for: workspace)
        #expect(store.recallChronologyTask(for: workspace) == first)
        #expect(store.recallChronologyTask(for: try await f.session.tripWorkspace(tripID: f.trip.trip.id)) == first)
        _ = try await f.session.saveTrip(id: f.trip.trip.id, title: "여행", start: f.trip.trip.start,
            end: f.trip.trip.end.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let longer = try await f.session.tripWorkspace(tripID: f.trip.trip.id)
        let second = store.recallChronologyTask(for: longer)
        #expect(second != first && first.isCancelled && !second.isCancelled)
        let days = try await second.value.days
        #expect(days == (try TripTravelChronology.build(workspace: longer, index: WorldTimeZoneResource.index.get()).days))
        store.tripWorkspace = longer
        await store.prepareRecallChronology(longer)
        #expect(store.recallChronology?.days == days && days.count == 3)
        store.resetTripSelection()
        #expect(store.recallChronologyBuild == nil)
    }

    /// Counts the chronology builds a test stands in, from whichever thread runs them.
    private final class BuildProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var started = 0, stopped = 0
        var starts: Int { lock.withLock { started } }
        var stops: Int { lock.withLock { stopped } }
        @discardableResult func start() -> Int { lock.withLock { started += 1; return started } }
        func stop() { lock.withLock { stopped += 1 } }
    }

    /// A map change asks again and keeps the build under way; a trip that leaves the screen, or a screen
    /// that stops asking, stops it and lets go of its workspace.
    @Test func timeZoneDaysStopWhenNoTripOnScreenWaitsForThem() async throws {
        let f = try await fixture(days: 2)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, workspace = try #require(store.tripWorkspace)
        let probe = BuildProbe()
        store.recallChronologyBuilder = { _, _ in
            probe.start()
            while !Task.isCancelled { usleep(2_000) }
            probe.stop()
            throw CancellationError()
        }
        let opening = Task { await store.prepareRecallChronology(workspace) }
        try await waitUntil { probe.starts == 1 }
        let build = try #require(store.recallChronologyBuild)
        // The map changes: the screen's task is replaced by one that asks for the same evidence.
        opening.cancel()
        store.redrawRecallMap()
        let mapChange = Task { await store.prepareRecallChronology(workspace) }
        try await Task.sleep(for: .milliseconds(700))
        #expect(store.recallChronologyBuild === build && !build.task.isCancelled && probe.starts == 1 && probe.stops == 0)

        // Another trip is opened: the old trip's build stops at once.
        store.tripWorkspace = nil
        mapChange.cancel()
        await mapChange.value
        await opening.value
        try await waitUntil { probe.stops == 1 }
        #expect(build.task.isCancelled && store.recallChronologyBuild == nil && probe.stops == 1)

        // The trip screen closes with its trip still loaded: no one asks again, so the build stops.
        store.tripWorkspace = workspace
        let reopened = Task { await store.prepareRecallChronology(workspace) }
        try await waitUntil { probe.starts == 2 }
        let second = try #require(store.recallChronologyBuild)
        reopened.cancel()
        await reopened.value
        #expect(second.task.isCancelled && store.recallChronologyBuild == nil && probe.stops == 2)
    }

    /// A chronology that could not be worked out is not kept: the next request for the same evidence
    /// works it out again instead of showing the old failure.
    @Test func aFailedTimeZoneDayBuildIsWorkedOutAgain() async throws {
        let f = try await fixture(days: 2)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, workspace = try #require(store.tripWorkspace)
        let probe = BuildProbe()
        store.recallChronologyBuilder = { workspace, _ in
            if probe.start() == 1 { throw LibraryError.temporal("시간대 경계를 읽지 못했습니다.") }
            return try TripTravelChronology.build(workspace: workspace, index: WorldTimeZoneResource.index.get())
        }
        await store.prepareRecallChronology(workspace)
        #expect(store.recallChronology == nil && !store.recallChronologyError.isEmpty && store.recallChronologyBuild == nil)
        // The next workspace read (not a refresh of the map's lines) asks again.
        store.tripWorkspace = store.tripWorkspace
        await store.prepareRecallChronology(workspace)
        #expect(probe.starts == 2 && store.recallChronologyError.isEmpty && store.recallChronology?.days.count == 2)
        // The chronology worked out is kept for the same evidence.
        let kept = try #require(store.recallChronologyBuild)
        #expect(store.recallChronologyTask(for: workspace) == kept.task && probe.starts == 2)
    }

    /// The maps are drawn again only when their lines or the trip's workspace change: a refresh that
    /// reads back the same lines leaves them as they are.
    @Test func theMapIsDrawnAgainOnlyWhenItsLinesChange() async throws {
        let f = try await fixture(days: 1)
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store, workspace = try #require(store.tripWorkspace)
        func map(east: Double) throws -> RecallMapWorkspace {
            let start = Date(timeIntervalSince1970: 1_781_400_000)
            let layer = RecallMapLayer(id: "walk", dayKey: nil, start: start, end: start.addingTimeInterval(600),
                geometry: [try GeoCoordinate(latitude: 10.5, longitude: 20.0), try GeoCoordinate(latitude: 10.5, longitude: east)],
                observationIDs: [], kind: .unreviewedHypothesis, title: "걷기", attribution: "", licenseURL: nil)
            return RecallMapWorkspace(tripRevisionID: workspace.revision.id, analysisID: nil,
                map: RecallMapSnapshot(layers: [layer], gapCount: 0, unknownPartCount: 0, multiDayRouteCount: 0, warnings: []))
        }
        var generation = store.recallMapGeneration
        store.recallMapState = nil
        #expect(store.recallMapGeneration == generation)
        store.recallMapState = try map(east: 20.01)
        #expect(store.recallMapGeneration != generation)
        generation = store.recallMapGeneration
        store.recallMapState = try map(east: 20.01)
        #expect(store.recallMapGeneration == generation)
        // The same line, ending somewhere else.
        store.recallMapState = try map(east: 20.02)
        #expect(store.recallMapGeneration != generation)
        generation = store.recallMapGeneration
        store.recallMapState = nil
        #expect(store.recallMapGeneration != generation)
        // The same workspace read again changes nothing; another one redraws over the same lines.
        generation = store.recallMapGeneration
        store.tripWorkspace = workspace
        #expect(store.recallMapGeneration == generation)
        store.tripWorkspace = nil
        #expect(store.recallMapGeneration != generation)
        generation = store.recallMapGeneration
        store.redrawRecallMap()
        #expect(store.recallMapGeneration != generation)
    }
}
