import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

struct ShellStatusLineTests {
    @Test @MainActor func theLastTripIsRememberedForAFewLibrariesInOneKey() throws {
        let suite = "journey.tests.lastTrips." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let older = UUID(), olderTrip = UUID()
        // The earlier form is still read, and dropped once that library's trip is chosen again.
        defaults.set(olderTrip.uuidString, forKey: "shell.lastTrip." + older.uuidString)
        #expect(ArchiveStore.lastTrip(of: older, defaults: defaults) == olderTrip)
        let libraries = (0...ArchiveStore.rememberedLibraries).map { _ in (UUID(), UUID()) }
        for (library, trip) in libraries { ArchiveStore.rememberLastTrip(trip, of: library, defaults: defaults) }
        let chosenAgain = UUID()
        ArchiveStore.rememberLastTrip(chosenAgain, of: older, defaults: defaults)
        #expect(defaults.object(forKey: "shell.lastTrip." + older.uuidString) == nil)
        #expect(ArchiveStore.lastTrip(of: older, defaults: defaults) == chosenAgain)
        #expect(ArchiveStore.lastTrip(of: libraries.last!.0, defaults: defaults) == libraries.last!.1)
        // Only the most recent few are kept, each library once.
        #expect(defaults.stringArray(forKey: ArchiveStore.lastTripsKey)?.count == ArchiveStore.rememberedLibraries)
        #expect(ArchiveStore.lastTrip(of: libraries[0].0, defaults: defaults) == nil)
        ArchiveStore.rememberLastTrip(chosenAgain, of: older, defaults: defaults)
        #expect(defaults.stringArray(forKey: ArchiveStore.lastTripsKey)?.filter { $0.hasPrefix(older.uuidString) }.count == 1)
    }

    @Test @MainActor func aTripChosenWhileATaskRunsOpensWhenTheTaskEnds() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-shell-status-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "여행 전환")
        let base = Date(timeIntervalSince1970: 1_750_000_000)
        let first = try await session.saveTrip(title: "첫 여행", start: base, end: base.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let second = try await session.saveTrip(title: "둘째 여행", start: base.addingTimeInterval(10 * 86400), end: base.addingTimeInterval(11 * 86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.navigation = "trips"
        store.selectedTripID = first.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: first.trip.id)
        #expect(!store.tripScreenAwaitsItsTrip)
        // A trip with no 경로 다시 찾기 says so for as long as it is open, without using the passing message.
        #expect(store.tripStandingNotice == "아직 도로를 따라 그리지 않았습니다 · ‘경로 다시 찾기’를 누르세요" && store.status.isEmpty)
        // The offer of the trip's missing map areas after a run comes once, and says nothing when nothing is known yet.
        store.offerMapDataOnce(tripID: first.trip.id)
        #expect(store.mapDataOfferedTripIDs == [first.trip.id])
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.mapDataEstimate == nil && store.status.isEmpty)
        store.offerMapDataOnce(tripID: second.trip.id)
        #expect(store.mapDataOfferedTripIDs == [first.trip.id])

        store.perform(blocksWindow: false) { try await Task.sleep(for: .milliseconds(200)) }
        store.selectedTripID = second.trip.id
        store.loadTripWorkspace()
        #expect(store.isBusy && store.tripWorkspace?.revision.trip.id == first.trip.id && store.tripScreenAwaitsItsTrip)
        #expect(store.tripStandingNotice == nil)
        for _ in 0..<200 where store.tripWorkspace?.revision.trip.id != second.trip.id {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!store.isBusy && store.tripWorkspace?.revision.trip.id == second.trip.id && !store.tripScreenAwaitsItsTrip)
        store.cancelRecallOpening()
    }

    /// 경로 다시 찾기's button and menu item read whether roads are being matched: a new count on the status
    /// line must not redraw them, only the run's start and end.
    @Test @MainActor func aRunningRefinementRedrawsItsButtonOnlyWhenItStartsAndEnds() async throws {
        final class Flag: @unchecked Sendable { var fired = false }
        let store = ArchiveStore()
        #expect(!store.isRefiningRoute)
        store.startRouteRefinement { try await Task.sleep(for: .seconds(30)) }
        #expect(store.isRefiningRoute)
        let flag = Flag()
        withObservationTracking { _ = store.isRefiningRoute } onChange: { flag.fired = true }
        store.refineActivity = "경로 찾는 중 3/6 · 2%"
        store.refineProgress = 0.02
        #expect(!flag.fired)
        store.cancelRouteRefinement()
        #expect(flag.fired && !store.isRefiningRoute)
        #expect(store.status == "경로 찾기를 멈췄습니다 · 다시 누르면 남은 이동만 찾습니다")
        // The stopped run ends later and leaves the flag off.
        for _ in 0..<40 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!store.isRefiningRoute)
        // A run that finishes turns it off too.
        store.startRouteRefinement {}
        #expect(store.isRefiningRoute)
        for _ in 0..<200 where store.isRefiningRoute { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!store.isRefiningRoute && store.refineActivity.isEmpty)
    }

    /// A passing message or a failure during a long 경로 다시 찾기 shows beside its bar; the bar and stop control stay.
    @Test @MainActor func aMessageDuringARouteSearchDoesNotHideItsBarAndStopControl() {
        let store = ArchiveStore()
        #expect(ArchiveStatusView.runningWork(of: store) == nil)
        store.startRouteRefinement { try await Task.sleep(for: .seconds(30)) }
        store.status = "사진 위치를 저장했습니다"
        #expect(ArchiveStatusView.runningWork(of: store) == .routeSearch)
        store.reportOnStatusLine("구간을 저장하지 못했습니다", LibraryError.temporal("다시 시도하세요."))
        #expect(store.currentStatusFailure != nil && ArchiveStatusView.runningWork(of: store) == .routeSearch)
        store.cancelRouteRefinement()
        #expect(ArchiveStatusView.runningWork(of: store) == nil)
    }

    @Test @MainActor func aTripNoticeStandsWhileItHoldsAndAFailureLeavesWithTheScreen() {
        let store = ArchiveStore()
        store.navigation = "trips"
        store.recallChronologyError = "시간대 자료 없음"
        #expect(store.tripStandingNotice == "현지 시간대를 불러오지 못해 여행의 지정 시간대로 표시합니다 · 시간대 자료 없음")
        store.recallOpening = .failed("읽기 실패")
        #expect(store.tripStandingNotice == "여행 자료를 모두 확인하지 못했습니다 · 읽기 실패")
        // Neither is the passing message, so the few-second clearing of that message cannot take them.
        #expect(store.status.isEmpty)
        store.navigation = "all"
        #expect(store.tripStandingNotice == nil)

        store.reportOnStatusLine("구간을 저장하지 못했습니다", LibraryError.temporal("다시 시도하세요."))
        #expect(store.currentStatusFailure != nil && !store.status.isEmpty)
        store.navigation = "trips"
        #expect(store.currentStatusFailure == nil && store.status.isEmpty && store.statusFailure == nil)

        store.reportOnStatusLine("구간을 저장하지 못했습니다", LibraryError.temporal("다시 시도하세요."))
        store.selectedTripID = UUID()
        #expect(store.status.isEmpty)

        store.reportOnStatusLine("구간을 저장하지 못했습니다", LibraryError.temporal("다시 시도하세요."))
        store.showStatusFailure()
        #expect(store.showsError && !store.errorMessage.isEmpty && store.status.isEmpty)
        // A line that says what could not be done titles the alert the same way; any other keeps the general title.
        #expect(store.errorTitle == "구간을 저장하지 못했습니다")
        store.showsError = false
        store.reportOnStatusLine("보관함을 열었습니다. 다음 실행 때 자동으로 다시 열 수는 없습니다", LibraryError.temporal("다시 시도하세요."))
        store.showStatusFailure()
        #expect(store.errorTitle == ArchiveStore.genericFailureTitle)

        // What was just done is not a failure and stays through a change of screen.
        store.status = "여행을 저장했습니다"
        store.navigation = "all"
        #expect(store.status == "여행을 저장했습니다")
    }

    /// An import or a backup runs on the status line, asks before Journey quits while it runs, and a
    /// failure says which work failed in the alert's title and on the status line.
    @Test @MainActor func copyingWorkNamesItsFailureAndCanBeStoppedBeforeQuitting() async throws {
        struct Broken: Error {}
        let store = ArchiveStore()
        store.perform(activity: "보관함 백업 중…", cancellable: true, blocksWindow: false, copying: .backup) {
            // Long past the reveal, so a busy test run still sees the work on the status line before it fails.
            try await Task.sleep(for: .milliseconds(3000)); throw Broken()
        }
        #expect(store.isBusy && store.copyingWork == .backup && store.canCancel)
        // After its first moments the work shows on the status line, not as a bar locking the window.
        for _ in 0..<300 where store.busyDisplay == .hidden { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.busyDisplay == .statusLine)
        for _ in 0..<800 where store.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!store.isBusy && store.copyingWork == nil)
        #expect(store.showsError && store.errorTitle == "백업하지 못했습니다")
        #expect(store.status.hasPrefix("백업하지 못했습니다 · "))
        // Trying again at once: once the new backup shows, the old failure leaves the line for its progress and 멈추기.
        store.showsError = false
        store.perform(activity: "보관함 백업 중…", cancellable: true, blocksWindow: false, copying: .backup) {
            try await Task.sleep(for: .seconds(30))
        }
        for _ in 0..<100 where store.busyDisplay == .hidden { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.busyDisplay == .statusLine && store.currentStatusFailure == nil && store.canCancel)
        await store.cancelAndWait()
        store.perform(activity: "보관함 백업 중…", cancellable: true, blocksWindow: false, copying: .backup) { throw Broken() }
        for _ in 0..<200 where store.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.currentStatusFailure != nil)
        // Behind the status line's 자세히, the alert keeps that title.
        store.showsError = false
        store.showStatusFailure()
        #expect(store.showsError && store.errorTitle == "백업하지 못했습니다")

        // 멈추고 종료 waits until the stopped import has ended before Journey quits.
        store.perform(activity: "사진을 가져오는 중…", cancellable: true, blocksWindow: false, copying: .importing) {
            try await Task.sleep(for: .seconds(30))
        }
        #expect(store.copyingWork == .importing)
        await store.cancelAndWait()
        #expect(!store.isBusy && store.copyingWork == nil)
        #expect(store.status == "작업을 취소했습니다. 이미 저장된 기록은 유지됩니다.")

        // Other work does not ask before quitting, and its failure keeps the general title.
        store.perform { throw Broken() }
        #expect(store.copyingWork == nil)
        for _ in 0..<200 where store.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.errorTitle == ArchiveStore.genericFailureTitle)
    }
}
