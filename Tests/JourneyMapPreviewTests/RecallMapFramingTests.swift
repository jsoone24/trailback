import Foundation
#if canImport(MapKit)
import MapKit
#endif
import SwiftUI
import Testing
@testable import JourneyCore
@testable import Journey

/// Fitting a map leaves the ends of what it frames off the edge, and changing the map arrangement
/// keeps the area each map shows rather than its zoom. Synthetic coordinates only.
@MainActor
struct RecallMapFramingTests {
    private let world = MKMapRect.world.size.width

    private func x(_ longitude: Double) -> Double {
        MKMapPoint(CLLocationCoordinate2D(latitude: 0, longitude: longitude)).x
    }

    /// Points from the left and right edges of a map `width` points wide showing `rect` to a span of
    /// longitudes laid out eastward from `west`.
    private func insets(of rect: MKMapRect, west: Double, span: Double, width: Double) -> (left: Double, right: Double) {
        var minX = x(west)
        while minX < rect.minX { minX += world }
        while minX - world >= rect.minX { minX -= world }
        let maxX = minX + span / 360 * world
        return ((minX - rect.minX) / rect.width * width, (rect.maxX - maxX) / rect.width * width)
    }

    @Test func aTripAlmostAsWideAsTheMapKeepsItsEndsOffTheEdge() throws {
        // About 162° of longitude across the date line, in a map about 1,300 points wide: just wide
        // enough at MapKit's farthest zoom of about 7.5 points per degree.
        let points = [try GeoCoordinate(latitude: 10, longitude: 130), try GeoCoordinate(latitude: 20, longitude: -68.2)]
        let viewport = CGSize(width: 1_300, height: 900)
        let rect = RecallMapStyle.fittedRect(points, viewport: viewport, margin: RecallMapStyle.fitMargin)
        let gap = insets(of: rect, west: 130, span: 161.8, width: viewport.width)
        #expect(gap.left >= RecallMapStyle.fitInset - 0.01)
        #expect(gap.right >= RecallMapStyle.fitInset - 0.01)
        #expect(abs(gap.left - gap.right) < 0.01)
        // Taking the map's proportions only adds room: the camera across the date line still
        // stands over the middle of the crossing.
        guard case let camera? = RecallMapStyle.fittedCamera(points, viewport: viewport, margin: RecallMapStyle.fitMargin).camera else {
            Issue.record("A fit across the date line is a camera"); return
        }
        let middle = 130 + 161.8 / 2 - 360
        #expect(abs(camera.centerCoordinate.longitude - middle) < 0.5)
    }

    /// A trip across the date line is framed by a camera worked out from the map's size. Opened before
    /// the map has its size, it is framed again once the size arrives, so it does not open zoomed in.
    @Test func aWideTripOpenedBeforeTheMapHasItsSizeIsFramedForItsSize() throws {
        let presentation = RecallMapPresentation(overview: true)
        let points = [try GeoCoordinate(latitude: 10, longitude: 140), try GeoCoordinate(latitude: 20, longitude: -60.43)]
        presentation.activate(tripID: UUID(), dayID: "d", overview: true, coordinates: points)
        let size = CGSize(width: 1_280, height: 1_500)
        presentation.recordViewportSize(size, deferProjection: false)
        let expected = try #require(RecallMapStyle.fittedCamera(points, viewport: size, margin: RecallMapStyle.fitMargin).camera)
        let shown = try #require(presentation.camera.camera)
        #expect(abs(shown.distance - expected.distance) < 1)
        #expect(abs(shown.centerCoordinate.longitude - expected.centerCoordinate.longitude) < 1e-6)
    }

    /// A map too narrow for the whole trip shows the end with most photos whole, inset from the edge,
    /// rather than cutting both ends: a wide trip in a 1,150-point map shows its busier east end, not
    /// the lone west stop.
    @Test func aMapTooNarrowForTheTripShowsTheBusierEndWhole() throws {
        let west = try GeoCoordinate(latitude: 10, longitude: 140)
        let east = try (0..<9).map { try GeoCoordinate(latitude: 20 + Double($0) * 0.5, longitude: -63.47 + Double($0) * 0.3) }
        let viewport = CGSize(width: 1_150, height: 1_400)
        let rect = RecallMapStyle.fittedRect([west] + east, viewport: viewport, margin: RecallMapStyle.fitMargin)
        // No more than MapKit shows at this width.
        #expect(rect.width / world * 360 <= 1_150 / 7.5 + 0.01)
        let eastmost = east.map(\.longitude).max() ?? 0
        var eastX = x(eastmost)
        while eastX < rect.minX { eastX += world }
        // Room east of the last stop for the names beside it.
        #expect((rect.maxX - eastX) / rect.width >= 0.1)
        var westX = x(west.longitude)
        while westX < rect.minX { westX += world }
        while westX - world >= rect.minX { westX -= world }
        #expect(westX < rect.minX || westX > rect.maxX)
    }

    @Test func aSmallTripKeepsTheUsualMargin() throws {
        let points = [try GeoCoordinate(latitude: 30, longitude: 5), try GeoCoordinate(latitude: 30.01, longitude: 5.1)]
        let rect = RecallMapStyle.fittedRect(points, viewport: CGSize(width: 900, height: 600), margin: RecallMapStyle.fitMargin)
        let span = x(5.1) - x(5)
        #expect(abs(rect.width - span * RecallMapStyle.fitMargin) < span * 0.001)
    }

    @Test func aNarrowMapStillKeepsTheInset() throws {
        let points = [try GeoCoordinate(latitude: 30, longitude: 5), try GeoCoordinate(latitude: 30.01, longitude: 5.1)]
        let rect = RecallMapStyle.fittedRect(points, viewport: CGSize(width: 150, height: 600), margin: RecallMapStyle.fitMargin)
        let gap = insets(of: rect, west: 5, span: 0.1, width: 150)
        #expect(gap.left >= RecallMapStyle.fitInset - 0.01)
        #expect(gap.right >= RecallMapStyle.fitInset - 0.01)
    }

    @Test func aReportedRegionGivesBackTheRectItCameFrom() {
        let north = MKMapPoint(CLLocationCoordinate2D(latitude: 70, longitude: 20))
        let south = MKMapPoint(CLLocationCoordinate2D(latitude: 10, longitude: 80))
        let rect = MKMapRect(x: north.x, y: north.y, width: south.x - north.x, height: south.y - north.y)
        let back = RecallMapStyle.mapRect(MKCoordinateRegion(rect))
        #expect(abs(back.minX - rect.minX) < rect.width * 0.001)
        #expect(abs(back.width - rect.width) < rect.width * 0.001)
        #expect(abs(back.minY - rect.minY) < rect.height * 0.001)
        #expect(abs(back.height - rect.height) < rect.height * 0.001)
    }

    @Test func aRegionAcrossTheDateLineStartsInsideTheWorld() {
        let region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 40, longitude: 180),
                                        span: MKCoordinateSpan(latitudeDelta: 30, longitudeDelta: 60))
        let rect = RecallMapStyle.mapRect(region)
        #expect(rect.minX >= 0 && rect.minX < world)
        #expect(abs(rect.minX - x(150)) < world * 0.0001)
        #expect(abs(rect.width - world / 6) < world * 0.0001)
    }

    private func same(_ a: MKMapRect?, _ b: MKMapRect?) -> Bool {
        guard let a, let b else { return false }
        return a.origin.x == b.origin.x && a.origin.y == b.origin.y && a.size.width == b.size.width && a.size.height == b.size.height
    }

    private func camera(latitude: Double, longitude: Double, distance: Double, heading: Double = 0) -> MapCamera {
        MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude), distance: distance, heading: heading, pitch: 0)
    }

    @Test func anotherArrangementKeepsTheAreaNotTheZoom() throws {
        let presentation = RecallMapPresentation()
        let trip = UUID()
        let points = [try GeoCoordinate(latitude: 10, longitude: 10), try GeoCoordinate(latitude: 11, longitude: 11)]
        presentation.recordViewportSize(CGSize(width: 640, height: 320), deferProjection: false)
        presentation.activate(tripID: trip, dayID: "d", overview: true, coordinates: points)
        // The owner moves the map: the area it shows is theirs.
        let region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 20, longitude: 30),
                                        span: MKCoordinateSpan(latitudeDelta: 10, longitudeDelta: 20))
        // The first camera reported after the opening fit is that fit's; the next is the owner's.
        presentation.recordCamera(camera(latitude: 10.5, longitude: 10.5, distance: 300_000), region: region, tripID: trip)
        presentation.recordCamera(camera(latitude: 20, longitude: 30, distance: 1_000_000), region: region, tripID: trip)
        presentation.keepVisibleArea()
        let area = RecallMapStyle.mapRect(region)
        let kept = try #require(presentation.camera.rect)
        #expect(kept.contains(area.origin) && kept.contains(MKMapPoint(x: area.maxX - 1, y: area.maxY - 1)))
        // Nothing to zoom from until the map reports the camera it settled on, so the old camera
        // (and its zoom) cannot come back.
        #expect(!presentation.canZoom)
        presentation.retainCamera()
        #expect(same(presentation.camera.rect, kept))
        // The map then stands twice as tall: the same area still fills its width.
        presentation.recordViewportSize(CGSize(width: 640, height: 640), deferProjection: false)
        let resized = try #require(presentation.camera.rect)
        #expect(abs(resized.width - area.width) < area.width * 0.001)
        #expect(abs(resized.height - area.width) < area.width * 0.001)
    }

    @Test func aMapHiddenAfterItsAreaWasKeptShowsThatAreaWhenItComesBack() throws {
        let presentation = RecallMapPresentation()
        let trip = UUID()
        let points = [try GeoCoordinate(latitude: 10, longitude: 10), try GeoCoordinate(latitude: 11, longitude: 11)]
        presentation.recordViewportSize(CGSize(width: 640, height: 320), deferProjection: false)
        presentation.activate(tripID: trip, dayID: "d", overview: true, coordinates: points)
        let region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 20, longitude: 30),
                                        span: MKCoordinateSpan(latitudeDelta: 10, longitudeDelta: 20))
        presentation.recordCamera(camera(latitude: 10.5, longitude: 10.5, distance: 300_000), region: region, tripID: trip)
        presentation.recordCamera(camera(latitude: 20, longitude: 30, distance: 1_000_000), region: region, tripID: trip)
        // The map is hidden by the change: it reports no camera, and the moment for its new size passes.
        presentation.keepVisibleArea(for: 0)
        // It comes back with the next change, at another size: the same area fills its width.
        presentation.keepVisibleArea()
        presentation.recordViewportSize(CGSize(width: 640, height: 640), deferProjection: false)
        let area = RecallMapStyle.mapRect(region)
        let resized = try #require(presentation.camera.rect)
        #expect(abs(resized.width - area.width) < area.width * 0.001)
        #expect(abs(resized.height - area.width) < area.width * 0.001)
    }

    @Test func theOwnersMoveAfterTheChangeIsNotUndoneByALateSize() async throws {
        let presentation = RecallMapPresentation()
        let trip = UUID()
        let points = [try GeoCoordinate(latitude: 10, longitude: 10), try GeoCoordinate(latitude: 11, longitude: 11)]
        presentation.recordViewportSize(CGSize(width: 640, height: 320), deferProjection: false)
        presentation.activate(tripID: trip, dayID: "d", overview: true, coordinates: points)
        let region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 20, longitude: 30),
                                        span: MKCoordinateSpan(latitudeDelta: 10, longitudeDelta: 20))
        presentation.recordCamera(camera(latitude: 10.5, longitude: 10.5, distance: 300_000), region: region, tripID: trip)
        presentation.recordCamera(camera(latitude: 20, longitude: 30, distance: 1_000_000), region: region, tripID: trip)
        presentation.keepVisibleArea(for: 5)
        // MapKit reports the camera it settled on at once: the area is still put back at a new size.
        presentation.recordCamera(camera(latitude: 20, longitude: 30, distance: 1_100_000), region: region, tripID: trip)
        presentation.recordViewportSize(CGSize(width: 640, height: 480), deferProjection: false)
        #expect(presentation.camera.rect != nil)
        // Later the owner drags the map; a size that arrives after that leaves their camera alone.
        try await Task.sleep(for: .milliseconds(600))
        let moved = camera(latitude: 30, longitude: 40, distance: 900_000)
        presentation.recordCamera(moved, region: region, tripID: trip)
        presentation.retainCamera()
        presentation.recordViewportSize(CGSize(width: 640, height: 640), deferProjection: false)
        #expect(presentation.camera.camera?.centerCoordinate.latitude == 30)
    }

    @Test func aTurnedMapKeepsItsCamera() throws {
        let presentation = RecallMapPresentation()
        let trip = UUID()
        let points = [try GeoCoordinate(latitude: 10, longitude: 10), try GeoCoordinate(latitude: 11, longitude: 11)]
        presentation.activate(tripID: trip, dayID: "d", overview: true, coordinates: points)
        let region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 20, longitude: 30),
                                        span: MKCoordinateSpan(latitudeDelta: 10, longitudeDelta: 20))
        presentation.recordCamera(camera(latitude: 10.5, longitude: 10.5, distance: 300_000), region: region, tripID: trip)
        presentation.recordCamera(camera(latitude: 20, longitude: 30, distance: 1_000_000, heading: 45), region: region, tripID: trip)
        presentation.keepVisibleArea()
        #expect(presentation.camera.camera?.heading == 45)
    }

    @Test func aFramedMapIsFramedAgainForItsNewSize() throws {
        let presentation = RecallMapPresentation()
        let trip = UUID()
        let points = [try GeoCoordinate(latitude: 10, longitude: 10), try GeoCoordinate(latitude: 11, longitude: 12)]
        presentation.recordViewportSize(CGSize(width: 640, height: 320), deferProjection: false)
        presentation.activate(tripID: trip, dayID: "d", overview: true, coordinates: points)
        // MapKit reports the camera the fit settled on: still framed, not the owner's.
        let region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 10.5, longitude: 11),
                                        span: MKCoordinateSpan(latitudeDelta: 2, longitudeDelta: 4))
        presentation.recordCamera(camera(latitude: 10.5, longitude: 11, distance: 400_000), region: region, tripID: trip)
        presentation.keepVisibleArea()
        presentation.recordViewportSize(CGSize(width: 640, height: 640), deferProjection: false)
        let expected = RecallMapStyle.fittedCamera(points, viewport: CGSize(width: 640, height: 640), margin: RecallMapStyle.fitMargin)
        #expect(same(presentation.camera.rect, expected.rect))
        #expect(presentation.camera.rect != nil)
    }

    @Test func aFitAfterTheArrangementChangedIsNotUndoneByTheNewSize() throws {
        let presentation = RecallMapPresentation()
        let trip = UUID()
        let points = [try GeoCoordinate(latitude: 10, longitude: 10), try GeoCoordinate(latitude: 11, longitude: 11)]
        presentation.recordViewportSize(CGSize(width: 640, height: 320), deferProjection: false)
        presentation.activate(tripID: trip, dayID: "d", overview: true, coordinates: points)
        let region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 20, longitude: 30),
                                        span: MKCoordinateSpan(latitudeDelta: 10, longitudeDelta: 20))
        // The first camera reported after the opening fit is that fit's; the next is the owner's.
        presentation.recordCamera(camera(latitude: 10.5, longitude: 10.5, distance: 300_000), region: region, tripID: trip)
        presentation.recordCamera(camera(latitude: 20, longitude: 30, distance: 1_000_000), region: region, tripID: trip)
        presentation.keepVisibleArea()
        // Another fit (a section of the route) comes first: the new size frames that, not the old area.
        let section = [try GeoCoordinate(latitude: 40, longitude: 40), try GeoCoordinate(latitude: 41, longitude: 41)]
        presentation.fit(section, force: true)
        let fitted = try #require(presentation.camera.rect)
        presentation.recordViewportSize(CGSize(width: 640, height: 640), deferProjection: false)
        #expect(same(presentation.camera.rect, fitted))
    }

    @Test func theMenuAndTheScreenShareOneArrangement() throws {
        let suite = "JourneyTests-MapMode-" + #function
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ArchiveStore.recallMapMode(raw: "", showsOverview: true) == "overview")
        #expect(ArchiveStore.recallMapMode(raw: "", showsOverview: false) == "day")
        #expect(ArchiveStore.recallMapMode(raw: "both", showsOverview: false) == "both")
        let store = ArchiveStore()
        store.setRecallMapMode("day", defaults: defaults)
        #expect(defaults.string(forKey: ArchiveStore.recallMapModeKey) == "day")
        #expect(defaults.bool(forKey: ArchiveStore.recallOverviewVisibleKey) == false)
        // 지도 전체 보기 frames only the maps on screen.
        let overview = store.recallOverviewPresentation.fitRequest, day = store.recallDayPresentation.fitRequest
        store.fitVisibleRecallMaps(defaults: defaults)
        #expect(store.recallOverviewPresentation.fitRequest == overview)
        #expect(store.recallDayPresentation.fitRequest == day + 1)
        store.setRecallMapMode("both", defaults: defaults)
        store.fitVisibleRecallMaps(defaults: defaults)
        #expect(store.recallOverviewPresentation.fitRequest == overview + 1)
        #expect(store.recallDayPresentation.fitRequest == day + 2)
    }

    @Test func anOpenedGroupZoomsInOnceAndGoesBackToTheCameraBefore() throws {
        let presentation = RecallMapPresentation()
        let trip = UUID()
        let points = [try GeoCoordinate(latitude: 10, longitude: 10), try GeoCoordinate(latitude: 10.1, longitude: 10.1)]
        presentation.recordViewportSize(CGSize(width: 640, height: 320), deferProjection: false)
        presentation.activate(tripID: trip, dayID: "d", overview: false, coordinates: points)
        // The owner's camera over some 10 km.
        let region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 10.05, longitude: 10.05),
                                        span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.1))
        presentation.recordCamera(camera(latitude: 10.05, longitude: 10.05, distance: 300_000), region: region, tripID: trip)
        let before = camera(latitude: 10.05, longitude: 10.05, distance: 20_000)
        presentation.recordCamera(before, region: region, tripID: trip)
        func metres(_ rect: MKMapRect?) -> Double { (rect?.width ?? 0) / MKMapPointsPerMeterAtLatitude(10.05) }
        // A group of photos 50 m apart opens close, never nearer than 320 m across.
        let near = [try GeoCoordinate(latitude: 10.05, longitude: 10.05), try GeoCoordinate(latitude: 10.0504, longitude: 10.05)]
        presentation.expand(onto: near)
        let opened = metres(presentation.camera.rect)
        #expect(opened >= 319 && opened < 1_000)
        // The map settles there; another group, 2 km wide, opened from it is framed whole, not zoomed further in.
        let close = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 10.05, longitude: 10.05),
                                       span: MKCoordinateSpan(latitudeDelta: 0.0015, longitudeDelta: 0.003))
        presentation.recordCamera(camera(latitude: 10.05, longitude: 10.05, distance: 600), region: close, tripID: trip)
        let wide = [try GeoCoordinate(latitude: 10.06, longitude: 10.06), try GeoCoordinate(latitude: 10.06, longitude: 10.078)]
        presentation.expand(onto: wide, stepIn: false)
        #expect(metres(presentation.camera.rect) > 2_000)
        // Back (Esc, 지도로 돌아가기 or a click on empty map): the camera from before the first group.
        presentation.closeExpansion()
        let back = try #require(presentation.camera.camera)
        #expect(back.centerCoordinate.latitude == before.centerCoordinate.latitude && back.distance == before.distance)
        #expect(presentation.expandedFrom == nil)
        // Closing again changes nothing.
        presentation.closeExpansion()
        #expect(presentation.camera.camera?.distance == before.distance)
    }

    @Test func theLaneWindowIsLeftOutOfTheKeyWhereItClipsNothing() throws {
        let presentation = RecallMapPresentation()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let line = RecallLaneLayout.Line(id: "a", start: start, end: start.addingTimeInterval(600),
            geometry: [try GeoCoordinate(latitude: 10, longitude: 10), try GeoCoordinate(latitude: 10, longitude: 40)])
        // Panning a whole-world view moves its centre but changes nothing it would leave out.
        let world = RecallMapWindow(latitude: 10, longitude: 0, latitudeSpan: 120, longitudeSpan: 360)
        let panned = RecallMapWindow(latitude: 20, longitude: 30, latitudeSpan: 120, longitudeSpan: 360)
        #expect(presentation.laneWindow([line], identity: 1, window: world, generation: 1) == nil)
        #expect(presentation.laneWindow([line], identity: 1, window: panned, generation: 1) == nil)
        // A narrow window that leaves part of the line out is kept, and one around all of it is not.
        let part = RecallMapWindow(latitude: 10, longitude: 10, latitudeSpan: 2, longitudeSpan: 4)
        #expect(presentation.laneWindow([line], identity: 1, window: part, generation: 1) == part)
        let around = RecallMapWindow(latitude: 10, longitude: 25, latitudeSpan: 20, longitudeSpan: 80)
        #expect(presentation.laneWindow([line], identity: 1, window: around, generation: 1) == nil)
    }
}
