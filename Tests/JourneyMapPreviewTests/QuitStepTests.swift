import Foundation
import Testing
@testable import Journey

@MainActor
struct QuitStepTests {
    @Test func aChoiceMadeDuringOtherWorkSaysSoOnTheStatusLine() {
        let store = ArchiveStore()
        #expect(store.panelChoiceGoesAhead(madeFor: nil))
        store.isBusy = true
        #expect(!store.panelChoiceGoesAhead(madeFor: nil))
        #expect(store.status == ArchiveStore.busyRetryStatus)
        store.isBusy = false
    }

    /// The window filled the screen at every launch after it had once been tiled: only the tiling is
    /// taken out of the saved frame, the size the owner gave it stays.
    @Test func theWindowOpensAtItsSavedSizeNotTiledAgain() throws {
        let tiled = "0 0 2005 1662 0 0 3008 1662 {\"tilingState\":{\"tilingPosition\":9,\"normalizedSize\":1,\"untiledFrame\":\"{{0, 296}, {1200, 1130}}\"}}"
        #expect(AppDelegate.untiledFrame(tiled) == "0 0 2005 1662 0 0 3008 1662 ")
        #expect(AppDelegate.untiledFrame("10 20 1260 820 0 0 3008 1662 ") == "10 20 1260 820 0 0 3008 1662 ")
        let name = "window-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name)); defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(tiled, forKey: AppDelegate.windowFrameKey)
        AppDelegate.forgetWindowTiling(in: defaults)
        #expect(defaults.string(forKey: AppDelegate.windowFrameKey) == "0 0 2005 1662 0 0 3008 1662 ")
    }
}
