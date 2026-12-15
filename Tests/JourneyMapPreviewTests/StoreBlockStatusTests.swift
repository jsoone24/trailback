import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// An offline store that cannot be read yet puts one sentence on the status line and never holds back
/// the question that asked. Synthetic; the shared opener finds no store on a machine without the drive.
@Suite(.serialized) @MainActor struct StoreBlockStatusTests {
    @Test func aBlockIsOneStatusLineAndNothingBlockedIsSilent() {
        let store = ArchiveStore()
        store.noteStoreBlock(nil)
        #expect(store.status.isEmpty)
        store.noteStoreBlock(.pending)
        #expect(store.status == OfflineStoreAccess.line(.pending))
        store.noteStoreBlock(.denied)
        #expect(store.status == OfflineStoreAccess.line(.denied))
    }

    @Test func anIdleReaderNeverReplacesAnotherLineAndSaysEachBlockOnce() {
        let store = ArchiveStore()
        store.status = "경로를 다시 찾았습니다"
        store.noteIdleStoreBlock(.pending)
        #expect(store.status == "경로를 다시 찾았습니다")
        store.status = ""
        store.noteIdleStoreBlock(.pending)
        #expect(store.status == OfflineStoreAccess.line(.pending))
        store.status = ""
        store.noteIdleStoreBlock(.pending)   // the same block is not said again
        #expect(store.status.isEmpty)
        store.noteIdleStoreBlock(.denied)    // another kind is
        #expect(store.status == OfflineStoreAccess.line(.denied))
    }

    @Test func theNameFieldWithNothingTypedAnswersWithinTheLimitEvenWithoutAPlaceStore() async {
        let store = ArchiveStore()
        let clock = ContinuousClock(), start = clock.now
        let point = try! GeoCoordinate(latitude: 10, longitude: 20)
        let found = await store.placeStopCandidates("", near: point, byFlight: false)
        #expect(found.last?.origin == .mapPoint && found.last?.name == "지도에서 찍은 자리")
        #expect(clock.now - start < .seconds(10))
    }
}
