import Foundation
#if canImport(MapKit)
import MapKit
#endif
import SwiftUI
import Testing
@testable import JourneyCore
@testable import Journey

/// Where a trip was left (its day and map cameras) comes back when it opens again, within a bounded
/// number of trips, from the app's defaults only.
@MainActor
struct RecallTripViewsTests {
    /// One defaults domain per test, named after it: reused run after run, never shared by two tests at once.
    private func withDefaults(function: String = #function, _ body: (UserDefaults) throws -> Void) throws {
        let suite = "JourneyTests-TripViews-\(function)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    private func days(_ count: Int) -> [TripRecallDay] {
        let start = Date(timeIntervalSince1970: 1_780_700_000)
        return (0..<count).map { (index: Int) -> TripRecallDay in
            let seconds: Int = 1_780_700_000 + index * 86_400
            let interval = DateInterval(start: start.addingTimeInterval(Double(index) * 86_400), duration: 86_400)
            let date: String = String(format: "2026-06-%02d", index + 1)
            return TripRecallDay(id: "travel:\(seconds)", number: index + 1, interval: interval, civilDay: date)
        }
    }

    private func camera(_ latitude: Double, distance: Double = 1_800) -> MapCamera {
        MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: latitude, longitude: -19.14), distance: distance, heading: 30, pitch: 0)
    }

    @Test func theDayAndCamerasComeBackAfterARelaunch() throws {
        try withDefaults { defaults in
            let trip = UUID(), tripDays = days(12)
            let views = RecallTripViews(defaults: defaults)
            views.select(tripDays[8], tripID: trip)
            views.keep(camera(37.71), tripID: trip, dayID: tripDays[8].id)
            views.keep(camera(40.0, distance: 2_000_000), tripID: trip, dayID: nil)
            views.flush()

            let reopened = RecallTripViews(defaults: defaults)
            #expect(reopened.day(of: trip, in: tripDays)?.number == 9)
            let day = try #require(reopened.camera(tripID: trip, dayID: tripDays[8].id))
            #expect(abs(day.centerCoordinate.latitude - 37.71) < 1e-9)
            #expect(day.distance == 1_800 && day.heading == 30)
            #expect(reopened.camera(tripID: trip, dayID: nil)?.distance == 2_000_000)
        }
    }

    @Test func aTripNeverOpenedHasNothingRemembered() throws {
        try withDefaults { defaults in
            let views = RecallTripViews(defaults: defaults)
            let trip = UUID()
            #expect(views.day(of: trip, in: days(3)) == nil)
            #expect(views.camera(tripID: trip, dayID: days(3)[0].id) == nil)
            #expect(views.camera(tripID: trip, dayID: nil) == nil)
            // Framing a trip never moved stores nothing.
            views.keep(nil, tripID: trip, dayID: days(3)[0].id)
            views.keep(nil, tripID: trip, dayID: nil)
            #expect(views.count == 0)
        }
    }

    @Test func aDayTheTripNoLongerHasFallsBackAndItsCameraIsNotUsed() throws {
        try withDefaults { defaults in
            let trip = UUID(), long = days(12)
            let views = RecallTripViews(defaults: defaults)
            views.select(long[10], tripID: trip)
            views.keep(camera(37.71), tripID: trip, dayID: long[10].id)
            // The trip was shortened to five days: no remembered day, so the screen opens on day 1, fitted.
            let short = Array(long.prefix(5))
            #expect(views.day(of: trip, in: short) == nil)
            #expect(views.camera(tripID: trip, dayID: short[0].id) == nil)
        }
    }

    @Test func choosingAnotherDayLetsGoOfTheDayCameraButNotTheWholeTripMap() throws {
        try withDefaults { defaults in
            let trip = UUID(), tripDays = days(4)
            let views = RecallTripViews(defaults: defaults)
            views.select(tripDays[1], tripID: trip)
            views.keep(camera(37.71), tripID: trip, dayID: tripDays[1].id)
            views.keep(camera(40.0), tripID: trip, dayID: nil)
            views.select(tripDays[2], tripID: trip)
            #expect(views.camera(tripID: trip, dayID: tripDays[2].id) == nil)
            #expect(views.camera(tripID: trip, dayID: tripDays[1].id) == nil)
            #expect(views.camera(tripID: trip, dayID: nil) != nil)
            // A late report from the day just left does not bring that day back.
            views.keep(camera(39.0), tripID: trip, dayID: tripDays[1].id)
            #expect(views.day(of: trip, in: tripDays)?.id == tripDays[2].id)
            #expect(views.camera(tripID: trip, dayID: tripDays[1].id) == nil)
        }
    }

    @Test func framingTheWholeScopeForgetsTheOwnersCamera() throws {
        try withDefaults { defaults in
            let trip = UUID(), tripDays = days(2)
            let views = RecallTripViews(defaults: defaults)
            views.select(tripDays[0], tripID: trip)
            views.keep(camera(37.71), tripID: trip, dayID: tripDays[0].id)
            views.keep(nil, tripID: trip, dayID: tripDays[0].id)
            #expect(views.camera(tripID: trip, dayID: tripDays[0].id) == nil)
            #expect(views.day(of: trip, in: tripDays)?.id == tripDays[0].id)
        }
    }

    @Test func onlyTheMostRecentTripsAreKept() throws {
        try withDefaults { defaults in
            let views = RecallTripViews(defaults: defaults, limit: 3)
            let trips = (0..<5).map { _ in UUID() }, tripDays = days(2)
            for trip in trips { views.select(tripDays[1], tripID: trip) }
            // The second trip, opened again, is the most recent.
            views.keep(camera(10), tripID: trips[1], dayID: nil)
            views.flush()
            let reopened = RecallTripViews(defaults: defaults, limit: 3)
            #expect(reopened.count == 3)
            #expect(reopened.view(of: trips[0]) == nil && reopened.view(of: trips[2]) == nil)
            #expect(reopened.view(of: trips[1]) != nil && reopened.view(of: trips[3]) != nil && reopened.view(of: trips[4]) != nil)
        }
    }

    @Test func aCameraIsWrittenAMomentAfterTheMapSettlesNotAtOnce() async throws {
        let suite = "JourneyTests-TripViews-" + #function
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let trip = UUID()
        let views = RecallTripViews(defaults: defaults, saveDelay: .milliseconds(50))
        for latitude in stride(from: 30.0, to: 31.0, by: 0.1) { views.keep(camera(latitude), tripID: trip, dayID: nil) }
        #expect(defaults.data(forKey: RecallTripViews.defaultsKey) == nil)
        // Written a moment later; under a loaded test run that moment can be long.
        let deadline = Date().addingTimeInterval(5)
        repeat { try await Task.sleep(for: .milliseconds(50)) } while defaults.data(forKey: RecallTripViews.defaultsKey) == nil && Date() < deadline
        let written = RecallTripViews(defaults: defaults)
        let kept = try #require(written.camera(tripID: trip, dayID: nil))
        #expect(abs(kept.centerCoordinate.latitude - 30.9) < 1e-6)
    }

    @Test func theDayKeptBeforeCamerasCarriesOver() throws {
        try withDefaults { defaults in
            let trip = UUID(), other = UUID(), tripDays = days(10)
            let legacy = [trip.uuidString: tripDays[6].id, other.uuidString: "2026-06-04"]
            defaults.set(String(decoding: try JSONEncoder().encode(legacy), as: UTF8.self), forKey: RecallTripViews.legacyDaysKey)
            let views = RecallTripViews(defaults: defaults)
            #expect(views.day(of: trip, in: tripDays)?.number == 7)
            // A plain date names the day whether the days are travel days or plain dates.
            #expect(views.day(of: other, in: tripDays)?.number == 4)
            #expect(defaults.string(forKey: RecallTripViews.legacyDaysKey) == nil)
            #expect(RecallTripViews(defaults: defaults).day(of: trip, in: tripDays)?.number == 7)
        }
    }

    @Test func anUnusableCameraIsNotKept() {
        let bad = MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: 0, longitude: 0), distance: .infinity)
        #expect(RecallTripView.Camera(bad) == nil)
    }

    @Test func aReopenedTripShowsItsCameraAndANewDayIsFramed() throws {
        try withDefaults { defaults in
            let trip = UUID(), tripDays = days(3)
            let views = RecallTripViews(defaults: defaults)
            views.select(tripDays[2], tripID: trip)
            views.keep(camera(37.71), tripID: trip, dayID: tripDays[2].id)
            let presentation = RecallMapPresentation(memory: views)
            let points = [try GeoCoordinate(latitude: 10, longitude: 10), try GeoCoordinate(latitude: 11, longitude: 11)]
            #expect(presentation.activate(tripID: trip, dayID: tripDays[2].id, overview: false, coordinates: points))
            #expect(presentation.camera.camera.map { abs($0.centerCoordinate.latitude - 37.71) < 1e-9 } == true)
            // Another day within the trip is framed whole, as before.
            views.select(tripDays[0], tripID: trip)
            #expect(presentation.activate(tripID: trip, dayID: tripDays[0].id, overview: false, coordinates: points))
            #expect(presentation.camera.camera == nil)
            // A trip never opened before is framed whole.
            let fresh = RecallMapPresentation(memory: views)
            #expect(fresh.activate(tripID: UUID(), dayID: tripDays[0].id, overview: false, coordinates: points))
            #expect(fresh.camera.camera == nil)
        }
    }

    @Test func theCameraAFitSettlesOnIsNotTheOwnersButAGestureIs() throws {
        try withDefaults { defaults in
            let trip = UUID(), tripDays = days(2)
            let views = RecallTripViews(defaults: defaults)
            views.select(tripDays[0], tripID: trip)
            let presentation = RecallMapPresentation(memory: views)
            let points = [try GeoCoordinate(latitude: 10, longitude: 10), try GeoCoordinate(latitude: 11, longitude: 11)]
            let day = tripDays[0].id
            presentation.activate(tripID: trip, dayID: day, overview: false, coordinates: points)
            let region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 10.5, longitude: 10.5),
                                            span: MKCoordinateSpan(latitudeDelta: 1, longitudeDelta: 1))
            // MapKit reports the fitted camera: not remembered, so the day still opens fitted.
            presentation.recordCamera(camera(10.5, distance: 200_000), region: region, tripID: trip, dayID: day)
            #expect(views.camera(tripID: trip, dayID: day) == nil)
            // The owner pans: remembered.
            presentation.recordCamera(camera(10.7, distance: 90_000), region: region, tripID: trip, dayID: day)
            #expect(views.camera(tripID: trip, dayID: day)?.distance == 90_000)
            // The owner asks for the whole day again: forgotten.
            presentation.fitScope(points, force: false)
            #expect(views.camera(tripID: trip, dayID: day) == nil)
        }
    }

    /// Opening a trip frames all of its photos, so the whole-trip map neither keeps the owner's
    /// camera nor opens on one kept before.
    @Test func theWholeTripMapAlwaysOpensOnTheWholeTrip() throws {
        try withDefaults { defaults in
            let trip = UUID(), tripDays = days(2)
            let views = RecallTripViews(defaults: defaults)
            views.keep(camera(37.71, distance: 5_000), tripID: trip, dayID: nil)
            let presentation = RecallMapPresentation(memory: views, overview: true)
            presentation.activate(tripID: trip, dayID: tripDays[0].id, overview: true, coordinates: fitPoints)
            #expect(presentation.camera.camera.map { abs($0.centerCoordinate.latitude - 37.71) < 1e-6 } != true)
            let other = UUID()
            presentation.activate(tripID: other, dayID: tripDays[0].id, overview: true, coordinates: fitPoints)
            presentation.recordCamera(camera(10.5, distance: 200_000), region: anyRegion, tripID: other)
            presentation.recordCamera(camera(10.7, distance: 90_000), region: anyRegion, tripID: other)
            #expect(views.camera(tripID: other, dayID: nil) == nil)
        }
    }

    /// The opening strip's days are plain dates; the open trip's are travel days.
    private func plainDay(_ day: TripRecallDay) -> TripRecallDay {
        TripRecallDay(id: day.displayDate, number: day.number, interval: day.interval)
    }

    private let fitPoints = [try! GeoCoordinate(latitude: 10, longitude: 10), try! GeoCoordinate(latitude: 11, longitude: 11)]
    private let anyRegion = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 10.5, longitude: 10.5),
                                               span: MKCoordinateSpan(latitudeDelta: 1, longitudeDelta: 1))

    @Test func aDayClickedWhileTheTripOpensKeepsTheOwnersZoomOnceItOpens() throws {
        try withDefaults { defaults in
            let trip = UUID(), tripDays = days(12)
            let views = RecallTripViews(defaults: defaults)
            views.select(plainDay(tripDays[8]), tripID: trip)
            // The day map shows the open trip's day, which takes the place of the date it was found by.
            views.select(tripDays[8], tripID: trip)
            let presentation = RecallMapPresentation(memory: views)
            presentation.activate(tripID: trip, dayID: tripDays[8].id, overview: false, coordinates: fitPoints)
            presentation.recordCamera(camera(10.5, distance: 200_000), region: anyRegion, tripID: trip, dayID: tripDays[8].id)
            presentation.recordCamera(camera(37.71), region: anyRegion, tripID: trip, dayID: tripDays[8].id)
            views.flush()
            let reopened = RecallTripViews(defaults: defaults)
            #expect(reopened.view(of: trip)?.dayID == tripDays[8].id)
            #expect(reopened.camera(tripID: trip, dayID: tripDays[8].id)?.distance == 1_800)
        }
    }

    @Test func theSameDayUnderANewIdKeepsItsCamera() throws {
        try withDefaults { defaults in
            let trip = UUID(), tripDays = days(12)
            let views = RecallTripViews(defaults: defaults)
            // Kept under a plain date (an older entry, or a day whose start moved after an edit).
            views.select(plainDay(tripDays[8]), tripID: trip)
            views.keep(camera(37.71), tripID: trip, dayID: tripDays[8].displayDate)
            views.flush()
            let reopened = RecallTripViews(defaults: defaults)
            #expect(reopened.day(of: trip, in: tripDays)?.id == tripDays[8].id)
            reopened.select(tripDays[8], tripID: trip)
            let presentation = RecallMapPresentation(memory: reopened)
            presentation.activate(tripID: trip, dayID: tripDays[8].id, overview: false, coordinates: fitPoints)
            #expect(presentation.camera.camera.map { abs($0.centerCoordinate.latitude - 37.71) < 1e-9 } == true)
            // Recomputed days within the session: the same date under another id is not another day.
            let moved = TripRecallDay(id: "travel:1", number: 9, interval: tripDays[8].interval, civilDay: tripDays[8].displayDate)
            reopened.select(moved, tripID: trip)
            presentation.activate(tripID: trip, dayID: moved.id, overview: false, coordinates: fitPoints)
            #expect(presentation.camera.camera.map { abs($0.centerCoordinate.latitude - 37.71) < 1e-9 } == true)
        }
    }

    @Test func zoomingOnTheDayShownInPlaceOfARemovedDayIsKept() throws {
        try withDefaults { defaults in
            let trip = UUID(), long = days(12)
            let views = RecallTripViews(defaults: defaults)
            views.select(long[10], tripID: trip)
            views.keep(camera(37.71), tripID: trip, dayID: long[10].id)
            let short = Array(long.prefix(5))
            #expect(views.day(of: trip, in: short) == nil)
            // The screen falls back to day 1, and the day map shows it.
            views.select(short[0], tripID: trip)
            #expect(views.camera(tripID: trip, dayID: short[0].id) == nil)
            views.keep(camera(39.0), tripID: trip, dayID: short[0].id)
            #expect(views.camera(tripID: trip, dayID: short[0].id)?.centerCoordinate.latitude == 39.0)
            #expect(views.day(of: trip, in: short)?.id == short[0].id)
        }
    }

    @Test func aFitReportedAgainIsStillNotTheOwnersCamera() throws {
        try withDefaults { defaults in
            let trip = UUID()
            let views = RecallTripViews(defaults: defaults)
            let presentation = RecallMapPresentation(memory: views)
            presentation.activate(tripID: trip, dayID: "d", overview: false, coordinates: fitPoints)
            presentation.recordCamera(camera(10.5, distance: 200_000), region: anyRegion, tripID: trip, dayID: "d", deferProjection: true)
            presentation.recordCamera(camera(10.5, distance: 200_000), region: anyRegion, tripID: trip, dayID: "d")
            presentation.recordCamera(camera(10.5, distance: 200_000), region: anyRegion, tripID: trip, dayID: "d")
            #expect(views.camera(tripID: trip, dayID: "d") == nil)
            presentation.recordCamera(camera(10.5, distance: 90_000), region: anyRegion, tripID: trip, dayID: "d")
            #expect(views.camera(tripID: trip, dayID: "d")?.distance == 90_000)
        }
    }

    @Test func aFitThatSettlesLateIsStillNotTheOwnersCamera() async throws {
        let suite = "JourneyTests-TripViews-" + #function
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let trip = UUID()
        let views = RecallTripViews(defaults: defaults)
        let presentation = RecallMapPresentation(memory: views)
        presentation.activate(tripID: trip, dayID: "d", overview: false, coordinates: fitPoints)
        // A big trip's map is first laid out on a busy main thread.
        try await Task.sleep(for: .milliseconds(2_200))
        presentation.recordCamera(camera(10.5, distance: 200_000), region: anyRegion, tripID: trip, dayID: "d")
        #expect(views.camera(tripID: trip, dayID: "d") == nil)
    }

    @Test func anUnusableReportLeavesTheRememberedCamera() throws {
        try withDefaults { defaults in
            let trip = UUID()
            let views = RecallTripViews(defaults: defaults)
            views.keep(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: 10, longitude: 179), distance: 5_000), tripID: trip, dayID: nil)
            views.keep(MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: 10, longitude: 181), distance: 5_000), tripID: trip, dayID: nil)
            #expect(views.camera(tripID: trip, dayID: nil)?.centerCoordinate.longitude == 179)
        }
    }
}
