import Testing
import Foundation
@testable import Journey
@testable import JourneyCore

/// 지도에서 보기 on a photo of the itinerary: which photos carry the pin, where the map goes for one,
/// and the request one click leaves for the map. Synthetic coordinates only.
@MainActor
struct RecallPhotoMapJumpTests {
    private static func point(_ latitude: Double, _ longitude: Double) -> GeoCoordinate {
        try! GeoCoordinate(latitude: latitude, longitude: longitude)
    }

    @Test func aPlacedPhotoGoesToItsPlacementAndARecordedOneToItsRecord() {
        let recorded = Self.point(10.5, 20.5), estimate = Self.point(10.6, 20.4)
        #expect(RecallPhotoMapJump.target(recorded: recorded, estimate: nil) == recorded)
        // Where the app or the owner put the photo is where the map draws it, so the map goes there.
        #expect(RecallPhotoMapJump.target(recorded: recorded, estimate: estimate) == estimate)
        #expect(RecallPhotoMapJump.target(recorded: nil, estimate: estimate) == estimate)
    }

    @Test func aPhotoNothingPlacesHasNowhereToGo() {
        #expect(RecallPhotoMapJump.target(recorded: nil, estimate: nil) == nil)
        // A 0°, 0° record is a device's empty answer, not a position.
        #expect(RecallPhotoMapJump.target(recorded: Self.point(0, 0), estimate: nil) == nil)
        #expect(RecallPhotoMapJump.target(recorded: Self.point(0, 0), estimate: Self.point(-33, 151)) == Self.point(-33, 151))
    }

    @Test func theLargePhotoAlwaysCarriesThePin() {
        for hovering in [false, true] {
            #expect(RecallPhotoMapJump.presence(.large, located: true, hovering: hovering) == .enabled)
            // Kept in place, unavailable, with the reason in its tooltip.
            #expect(RecallPhotoMapJump.presence(.large, located: false, hovering: hovering) == .unavailable)
        }
        #expect(RecallPhotoMapJump.help(located: false) != RecallPhotoMapJump.help(located: true))
    }

    @Test func aThumbnailCarriesThePinUnderThePointerAndOnlyWhenItLeadsSomewhere() {
        #expect(RecallPhotoMapJump.presence(.thumbnail, located: true, hovering: true) == .enabled)
        #expect(RecallPhotoMapJump.presence(.thumbnail, located: true, hovering: false) == .hidden)
        #expect(RecallPhotoMapJump.presence(.thumbnail, located: false, hovering: true) == .hidden)
        #expect(RecallPhotoMapJump.presence(.thumbnail, located: false, hovering: false) == .hidden)
    }

    @Test func theDayMapFramesThePhotoCloserThanTheWholeTripMap() {
        #expect(RecallPhotoMapJump.radius(overview: false) == 250)
        #expect(RecallPhotoMapJump.radius(overview: false) < RecallPhotoMapJump.radius(overview: true))
    }

    @Test func oneClickSelectsThePhotoAndAsksTheMapForIt() {
        let store = ArchiveStore()
        let first = UUID(), second = UUID()
        store.showPhotoOnMap(first)
        #expect(store.selectedPhotoID == first)
        #expect(store.mapPhotoZoom?.photoID == first)
        // The same photo asked again is a new request: the map returns to it after the owner moved away.
        let token = store.mapPhotoZoom?.token
        store.showPhotoOnMap(first)
        #expect(store.mapPhotoZoom?.photoID == first)
        #expect(store.mapPhotoZoom?.token != token)
        store.showPhotoOnMap(second)
        #expect(store.selectedPhotoID == second)
        #expect(store.mapPhotoZoom?.photoID == second)
    }
}
