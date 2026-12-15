import Foundation
import JourneyCore
import Testing
@testable import Journey

/// The open trip's idle landmark recognition and the readers behind it, when the drive holding the place
/// store has not answered macOS yet: the trip is not given up on, the one status line says why, and the
/// readers start again by themselves once the drive has answered. The place store is a stand-in that answers
/// as told; no drive is touched.
@MainActor
struct IdleStoreBlockTests {
    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0
        private let pendingFor: Int
        init(pendingFor: Int) { self.pendingFor = pendingFor }
        var count: Int { lock.withLock { asked } }
        func next() -> OfflineStoreAccess.Resolution<OfflinePlaceStore> {
            let n = lock.withLock { asked += 1; return asked }
            return n <= pendingFor ? .init(store: nil, block: .pending) : .init(store: nil)
        }
    }

    private func openTrip(_ store: ArchiveStore) async throws -> (UUID, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-idle-block-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "대기")
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "대기", start: start, end: start.addingTimeInterval(86_400), timeZoneID: "UTC",
                                              photoIDs: [], evidenceSourceIDs: [])
        store.session = session
        store.selectedTripID = trip.trip.id
        let workspace = try await session.tripWorkspace(tripID: trip.trip.id)
        store.tripWorkspace = workspace
        store.recallChronology = try TripTravelChronology.build(workspace: workspace, index: WorldTimeZoneResource.index.get())
        return (trip.trip.id, root)
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
    }

    @Test(.enabled(if: !LocalAIFeature.sceneReading.isOn())) func aPendingDriveLeavesTheTripToBeAskedAgainAndTheReadersStartOnceItHasAnswered() async throws {
        let store = ArchiveStore()
        let (tripID, root) = try await openTrip(store); defer { try? FileManager.default.removeItem(at: root) }
        let answers = Answers(pendingFor: 2)
        store.readPlaceStore = { answers.next() }
        store.idleStoreRetryDelays = [.milliseconds(200), .milliseconds(200), .milliseconds(200)]

        store.startBackgroundLandmarkRecognition()
        #expect(store.landmarkRecognitionStarted.contains(tripID))
        // The first ask finds the drive silent: the trip is forgotten again, the one line says why, and the asking starts.
        try await until { answers.count >= 1 && store.idleStoreRetry != nil }
        #expect(store.status == OfflineStoreAccess.line(.pending))
        #expect(store.idleStoreRetry != nil)
        // The next probe is still pending; the one after answers, and recognition is started anew for the trip
        // (asked a third and fourth time: the probe, then the restarted recognition).
        try await until { answers.count >= 4 && store.idleStoreRetry == nil }
        #expect(answers.count >= 4)
        #expect(store.idleStoreRetry == nil)
        // The restarted recognition found no store and no visits kept: the trip stays open to the next ask.
        try await until { !store.landmarkRecognitionStarted.contains(tripID) }
        #expect(!store.landmarkRecognitionStarted.contains(tripID) && store.recallLandmarkVisits == nil)
        store.stopBackgroundSceneReading()
    }

    @Test func aDriveThatIsNotPendingStartsNoAskingAndLeavesTheOwnersLineAlone() async throws {
        let store = ArchiveStore()
        store.status = "경로 다시 찾는 중"
        store.noteIdleStoreBlock(.denied)
        #expect(store.idleStoreRetry == nil && store.status == "경로 다시 찾는 중")
        store.noteIdleStoreBlock(.pending)
        #expect(store.idleStoreRetry != nil && store.status == "경로 다시 찾는 중")
        store.stopBackgroundSceneReading()
        #expect(store.idleStoreRetry == nil)
    }
}
