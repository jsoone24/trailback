import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// A photo, a place or a stretch asked for from the itinerary: which map looks at it, and when the
/// whole-trip map goes back to its view. Synthetic day keys and coordinates only.
struct RecallMapFocusRuleTests {
    @Test func withBothMapsOnlyTheDayMapLooks() {
        #expect(RecallMapFocusRule.follows(overview: false, mapMode: "both"))
        #expect(!RecallMapFocusRule.follows(overview: true, mapMode: "both"))
    }

    @Test func aMapShownAloneLooks() {
        #expect(RecallMapFocusRule.follows(overview: true, mapMode: "overview"))
        #expect(RecallMapFocusRule.follows(overview: false, mapMode: "day"))
    }

    @Test func theWholeTripMapGoesBackWhenAnotherDayIsChosen() {
        #expect(RecallMapFocusRule.returnsOnDayChange(heldFor: "day-1", to: "day-2"))
        // A look at a photo of another day chose that day itself: the map stays on the photo.
        #expect(!RecallMapFocusRule.returnsOnDayChange(heldFor: "day-2", to: "day-2"))
        // Nothing looked at: the map is left as it is.
        #expect(!RecallMapFocusRule.returnsOnDayChange(heldFor: nil, to: "day-2"))
    }
}

/// The whole-trip map held on a look from the itinerary goes back to the whole trip it framed.
@MainActor
struct RecallMapHoldTests {
    private static func point(_ latitude: Double, _ longitude: Double) -> GeoCoordinate {
        try! GeoCoordinate(latitude: latitude, longitude: longitude)
    }

    @Test func aLookHeldOnTheWholeTripGoesBackToTheWholeTrip() {
        let map = RecallMapPresentation(overview: true)
        map.viewportSize = CGSize(width: 640, height: 480)
        map.fitScope([Self.point(10, 20), Self.point(12, 25)])
        let whole = map.camera
        map.hold(dayID: "day-1")
        map.fitArea(around: Self.point(10.1, 20.1), radius: 400)
        // A second look keeps the first view to go back to, and takes its own day.
        map.hold(dayID: "day-2")
        #expect(map.heldDayID == "day-2")
        #expect(map.camera != whole)
        map.releaseHold()
        #expect(map.heldDayID == nil)
        #expect(map.camera == whole)
    }

    @Test func nothingHeldLeavesTheMapAsItIs() {
        let map = RecallMapPresentation(overview: true)
        map.viewportSize = CGSize(width: 640, height: 480)
        map.fitArea(around: Self.point(10.1, 20.1), radius: 400)
        let shown = map.camera, asked = map.fitRequest
        map.releaseHold()
        #expect(map.camera == shown)
        #expect(map.fitRequest == asked)
    }
}
