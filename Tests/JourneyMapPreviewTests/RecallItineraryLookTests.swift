import Foundation
import Testing
import JourneyCore
@testable import Journey

/// How an itinerary block reads: a place is a card, a move a rail in its line's style, and photos taken
/// during a move name no area around them. Synthetic names only.
@Suite struct RecallItineraryLookTests {
    private typealias Look = RecallItineraryLook

    @Test func aPlaceIsACardAndAMoveARailInItsLinesStyle() {
        #expect(Look.decoration(.place, look: nil) == .fill)
        // A place keeps its card whatever line a move beside it has.
        #expect(Look.decoration(.place, look: .observed) == .fill)
        #expect(Look.decoration(.move, look: .unknown) == .rail(.unknown))
        #expect(Look.decoration(.move, look: .inferred) == .rail(.inferred))
        #expect(Look.decoration(.move, look: .observed) == .rail(.observed))
    }

    @Test func aMoveWhoseLineIsNotKnownIsDrawnUnconfirmed() {
        #expect(Look.decoration(.move, look: nil) == .rail(.unknown))
    }

    @Test func theRailKeepsTheLinesDashesAtItsOwnWidth() {
        for look in [RecallHopLook.observed, .inferred, .unknown] {
            let rail = Look.railStroke(look)
            #expect(rail.lineWidth == Look.railWidth)
            #expect(rail.dash == look.stroke.dash)
        }
        #expect(Look.railStroke(.observed).dash.isEmpty)
        #expect(!Look.railStroke(.inferred).dash.isEmpty)
    }

    @Test func photosTakenDuringAMoveNameNoAreaAroundThem() {
        var asked = 0
        let area: () -> String? = { asked += 1; return "Area A" }
        #expect(Look.galleryName(.context, inMove: true, area: area) == nil)
        #expect(Look.galleryName(.nearbyPhotos, inMove: true, area: area) == nil)
        // The area is not even looked up there.
        #expect(asked == 0)
        // A move's context still says its own title.
        #expect(Look.galleryName(.context, inMove: true, groupTitle: "Ride", area: area) == "Ride")
    }

    @Test func photosOutsideAMoveStillNameTheirArea() {
        let area: () -> String? = { "Area A" }
        let around = String(localized: "\(String(describing: "Area A")) 주변")
        #expect(Look.galleryName(.nearbyPhotos, inMove: false, area: area) == around)
        #expect(Look.galleryName(.context, inMove: false, area: area) == around)
        #expect(Look.galleryName(.context, inMove: false, groupTitle: "Ride", area: area) == "Ride")
        // The owner's own place name stands in a move or not; a heading above names the place instead.
        #expect(Look.galleryName(.humanPlace, inMove: true, placeName: "Place B", area: area) == "Place B")
        #expect(Look.galleryName(.nearbyPhotos, inMove: false, placeHeadingAbove: true, area: area) == nil)
        #expect(Look.galleryName(.unlocated, inMove: false, area: area) == nil)
    }

    @Test func aRideIsDrawnInItsLeastCertainLegsLine() {
        #expect(RecallItineraryLook.weakest([.observed, .inferred, .observed]) == .inferred)
        #expect(RecallItineraryLook.weakest([.inferred, .unknown]) == .unknown)
        #expect(RecallItineraryLook.weakest([.observed]) == .observed)
        #expect(RecallItineraryLook.weakest([]) == nil)
    }
}
