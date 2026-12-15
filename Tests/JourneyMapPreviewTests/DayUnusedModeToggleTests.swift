import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// 이날 타지 않은 이동 수단: a mode set and unset several times in a row shows each click at once, even while
/// other work runs; the last choice is what is saved; the day is worked out again once afterwards; and
/// each click is one undo step. A synthetic trip without photos.
@Suite(.serialized) @MainActor struct DayUnusedModeToggleTests {
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
    }

    @Test func repeatedClicksSettleOnTheLastChoiceWithOneRecalculationAndUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-day-modes-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "수단")
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "여행", start: start, end: start.addingTimeInterval(2 * 86400 - 1),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        _ = try await session.saveTripUnusedModes(tripID: trip.trip.id, modes: [.flight])
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        let day = try #require(try TripRecallDay.days(for: trip.trip).first)
        let undo = UndoManager()
        undo.groupsByEvent = false
        func click(_ mode: TravelMode, _ unused: Bool) {
            undo.beginUndoGrouping()
            store.setDayUnusedMode(mode, unused: unused, on: day, undoManager: undo)
            undo.endUndoGrouping()
        }
        func shown() throws -> Set<TravelMode> { store.dayUnusedModes(on: day, in: try #require(store.tripWorkspace)) }

        // Other work is running: the clicks are not held back by it.
        store.isBusy = true
        for unused in [true, false, true, false, true] {
            click(.rail, unused)
            #expect(try shown() == (unused ? [.rail] : []))
        }
        click(.ferry, true)
        click(.ferry, false)
        #expect(try shown() == [.rail])
        #expect(undo.undoActionName == "이동 수단 바꾸기")
        // Saved and read back while the work goes on; the day waits for it to end before its one recalculation.
        try await waitUntil { store.pendingDayUnusedModes.isEmpty }
        #expect(store.tripWorkspace?.unusedModes(onDay: day.id) == [.rail])
        #expect(try await session.tripWorkspace(tripID: trip.trip.id).unusedModes(onDay: day.id) == [.rail])
        #expect(store.tripWorkspace?.unusedModes == [.flight])
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.dayUnusedModeRecalculations == 0)
        store.isBusy = false
        try await waitUntil { store.dayUnusedModeRecalculations > 0 }
        try await Task.sleep(for: .milliseconds(1_000))
        #expect(store.dayUnusedModeRecalculations == 1)

        // ⌘Z takes back the last click (ferry off → ferry on), then the one before it.
        undo.undo()
        #expect(try shown() == [.rail, .ferry])
        undo.undo()
        #expect(try shown() == [.rail])
        undo.redo()
        #expect(try shown() == [.rail, .ferry])
        try await waitUntil { store.pendingDayUnusedModes.isEmpty && store.dayUnusedModeRecalculations == 2 }
        #expect(try await session.tripWorkspace(tripID: trip.trip.id).unusedModes(onDay: day.id) == [.rail, .ferry])
        #expect(store.dayUnusedModeRecalculations == 2)
        store.backgroundMatching.running?.cancel()
        try await waitUntil { !store.isBusy }
    }

    /// A whole-trip matching runs behind the screen (and another waits behind it): choices on two days
    /// neither cancel nor replace it; each day is worked out once, one after the other, after it ends.
    @Test func dayRunsWaitBehindRunningMatchingOneDayAtATime() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-day-modes-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "수단")
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "여행", start: start, end: start.addingTimeInterval(2 * 86400 - 1),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        let days = try TripRecallDay.days(for: trip.trip)
        try #require(days.count == 2)
        let (gate, release) = AsyncStream<Void>.makeStream()
        let running = Task { @MainActor in
            for await _ in gate {}
            store.backgroundMatching.running = nil
        }
        store.backgroundMatching.running = running
        store.backgroundMatching.queued = 1
        store.setDayUnusedMode(.rail, unused: true, on: days[0], undoManager: nil)
        store.setDayUnusedMode(.ferry, unused: true, on: days[1], undoManager: nil)
        try await waitUntil { store.pendingDayUnusedModes.isEmpty }
        try await Task.sleep(for: .milliseconds(1_200))
        #expect(!running.isCancelled && store.backgroundMatching.running != nil)
        #expect(store.dayUnusedModeRecalculations == 0)
        #expect(store.tripWorkspace?.unusedModes(onDay: days[0].id) == [.rail])
        #expect(store.tripWorkspace?.unusedModes(onDay: days[1].id) == [.ferry])
        release.finish()
        await running.value
        try await Task.sleep(for: .milliseconds(500))
        // The queued matching has not started yet: the days still wait for it.
        #expect(store.dayUnusedModeRecalculations == 0 && !running.isCancelled)
        store.backgroundMatching.queued = 0
        try await waitUntil { store.dayUnusedModeRecalculations == 2 && !store.isBusy }
        #expect(store.dayUnusedModeRecalculations == 2)
        #expect(store.dayUnusedModeDays.isEmpty)
        try await waitUntil { !store.isBusy }
    }

    /// The owner leaves the trip within a moment of a choice: the choice is saved, its day waits, ⌘Z on the
    /// other trip still takes it back on the first one, and the day is worked out when that trip opens again.
    @Test func aChoiceOnALeftTripIsUndoneThereAndRecalculatedOnReturn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-day-modes-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "수단")
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let first = try await session.saveTrip(title: "여행", start: start, end: start.addingTimeInterval(86400 - 1),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let other = try await session.saveTrip(title: "다른 여행", start: start.addingTimeInterval(10 * 86400),
            end: start.addingTimeInterval(11 * 86400 - 1), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.selectedTripID = first.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: first.trip.id)
        let day = try #require(try TripRecallDay.days(for: first.trip).first)
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        store.setDayUnusedMode(.rail, unused: true, on: day, undoManager: undo)
        undo.endUndoGrouping()
        store.selectedTripID = other.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: other.trip.id)
        func saved() async throws -> Set<TravelMode> { try await session.tripWorkspace(tripID: first.trip.id).unusedModes(onDay: day.id) }
        try await waitUntil { store.pendingDayUnusedModes.isEmpty }
        try await Task.sleep(for: .milliseconds(1_200))
        #expect(try await saved() == [.rail])
        #expect(store.dayUnusedModeRecalculations == 0)
        #expect(store.dayUnusedModeDays.keys.contains { $0.tripID == first.trip.id })

        undo.undo()
        try await waitUntil { store.pendingDayUnusedModes.isEmpty }
        await store.dayUnusedModeWrites?.value
        #expect(try await saved() == [])
        undo.redo()
        try await waitUntil { store.pendingDayUnusedModes.isEmpty }
        await store.dayUnusedModeWrites?.value
        #expect(try await saved() == [.rail])
        #expect(store.dayUnusedModeRecalculations == 0)

        store.selectedTripID = first.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: first.trip.id)
        store.resumeDayUnusedModeDays()
        try await waitUntil { store.dayUnusedModeRecalculations == 1 && !store.isBusy }
        #expect(store.dayUnusedModeRecalculations == 1 && store.dayUnusedModeDays.isEmpty)
        #expect(store.tripWorkspace?.unusedModes(onDay: day.id) == [.rail])
        try await waitUntil { !store.isBusy }
    }
}
