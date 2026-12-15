import Foundation
import JourneyCore
import Testing
@testable import Journey

/// The landmark check asks this Mac's model only while 사진 장면 읽기 is on: off (as on a new install,
/// and in this test process) nothing starts and no question waits to be sent.
@MainActor
struct LandmarkCheckGateTests {
    @Test(.enabled(if: !LocalAIFeature.sceneReading.isOn())) func withScenesOffNoLandmarkQuestionIsSent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-landmark-gate-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "명소")
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "명소", start: start, end: start.addingTimeInterval(86_400), timeZoneID: "UTC",
                                              photoIDs: [], evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        // The trip is open and nothing else runs: only the switch holds the question back.
        #expect(!store.isBusy && store.backgroundMatching.running == nil)
        #expect(await store.waitToAskModel(tripID: trip.trip.id) == false)
        store.startBackgroundSceneReading()
        #expect(store.sceneReading == nil && store.sceneActivity.isEmpty)
    }
}
