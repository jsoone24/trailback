import Testing
import Foundation
#if canImport(MapKit)
import MapKit
#endif
import SwiftUI
@testable import Journey
@testable import JourneyCore

/// Placing the pointer on the map without asking the map's proxy on every move, naming what lies
/// under a resting pointer once the camera settles, and the trip map's lines staying the same map
/// content when only the camera or the chosen photo changes. Synthetic coordinates only.
@MainActor
struct RecallMapHoverPlacementTests {
    private static let world = MKMapSize.world.width
    private static let size = CGSize(width: 400, height: 300)
    /// A view of about 3.6° by 2.7° somewhere in the northern hemisphere.
    private static let rect = MKMapRect(x: 0.55 * world, y: 0.38 * world, width: 0.01 * world, height: 0.0075 * world)

    /// What the map shows at a view point for a north-up, untilted camera on `rect`.
    private static func shown(_ rect: MKMapRect, _ point: CGPoint, size: CGSize = size) -> GeoCoordinate {
        let coordinate = MKMapPoint(x: rect.minX + Double(point.x) / Double(size.width) * rect.width,
            y: rect.minY + Double(point.y) / Double(size.height) * rect.height).coordinate
        return try! GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
    private static func close(_ a: GeoCoordinate?, _ b: GeoCoordinate, within degrees: Double = 1e-7) -> Bool {
        guard let a else { return false }
        var dLongitude = (a.longitude - b.longitude).magnitude
        if dLongitude > 180 { dLongitude = 360 - dLongitude }
        return (a.latitude - b.latitude).magnitude < degrees && dLongitude < degrees
    }

    @Test func aSettledCameraAndThreeOfTheMapsConversionsPlaceThePointerAlike() throws {
        let rect = Self.rect
        let fromCamera = try #require(RecallMapScreenPlacement(visible: rect, size: Self.size, heading: 0, pitch: 0))
        let at = CGPoint(x: 120, y: 90)
        let fromMap = try #require(RecallMapScreenPlacement(at: at, step: 8, here: Self.shown(rect, at),
            right: Self.shown(rect, CGPoint(x: 128, y: 90)), below: Self.shown(rect, CGPoint(x: 120, y: 98))))
        for point in [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 150), CGPoint(x: 399, y: 12), CGPoint(x: 33, y: 299)] {
            #expect(Self.close(fromCamera.place(point)?.coordinate, Self.shown(rect, point)))
            #expect(Self.close(fromMap.place(point)?.coordinate, Self.shown(rect, point), within: 1e-6))
        }
        // Eight screen points reach as far on the map from either.
        let reach = rect.width / Self.world / Double(Self.size.width) * 8
        #expect(abs((fromCamera.place(.zero)?.radius ?? 0) - reach) < 1e-12)
        #expect(abs((fromMap.place(.zero)?.radius ?? 0) - reach) < 1e-9)

        // Across the antimeridian the longitude comes back into range on the other side.
        let across = MKMapRect(x: 0.995 * Self.world, y: 0.38 * Self.world, width: 0.01 * Self.world, height: 0.0075 * Self.world)
        let wrapped = try #require(RecallMapScreenPlacement(visible: across, size: Self.size, heading: 0, pitch: 0).flatMap { $0.place(CGPoint(x: 399, y: 150)) })
        #expect(wrapped.coordinate.longitude < -178 && wrapped.coordinate.longitude >= -180)
        let left = try #require(RecallMapScreenPlacement(visible: across, size: Self.size, heading: 0, pitch: 0).flatMap { $0.place(CGPoint(x: 1, y: 150)) })
        #expect(left.coordinate.longitude > 178)

        // A turned or tilted map does not lie evenly in its rect: its placement comes from the map.
        #expect(RecallMapScreenPlacement(visible: rect, size: Self.size, heading: 30, pitch: 0) == nil)
        #expect(RecallMapScreenPlacement(visible: rect, size: Self.size, heading: 0, pitch: 20) == nil)
        #expect(RecallMapScreenPlacement(visible: rect, size: Self.size, heading: 359.8, pitch: 0) != nil)
        #expect(RecallMapScreenPlacement(visible: rect, size: .zero, heading: 0, pitch: 0) == nil)
    }

    /// Waits for what the hover settles to, up to five seconds, so a busy machine does not turn a slow
    /// debounce into a failure and a quick one does not wait.
    private static func until(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func theLabelUnderARestingPointerComesBackWhenTheCameraSettles() async throws {
        let first = Self.rect
        // A wheel zoom out around the view's middle: the second line now lies under the pointer.
        let second = MKMapRect(x: first.minX - first.width / 2, y: first.minY - first.height / 2 + first.height * 0.6,
            width: first.width * 2, height: first.height * 2)
        let middle = CGPoint(x: 200, y: 150)
        let hover = RecallMapHover()
        // A resting mouse with no button down, whatever the real one does while the tests run.
        hover.mouse = { (false, CGPoint(x: 500, y: 500)) }
        hover.resize(to: Self.size)
        await hover.rebuild([
            RecallMapHover.Target(id: "first", dayNumber: 1, geometry: [Self.shown(first, CGPoint(x: 0, y: 150)), Self.shown(first, CGPoint(x: 400, y: 150))]),
            RecallMapHover.Target(id: "second", dayNumber: 2, geometry: [Self.shown(second, CGPoint(x: 0, y: 150)), Self.shown(second, CGPoint(x: 400, y: 150))]),
        ])
        var asked = 0
        let noMap: (CGPoint) -> RecallMapScreenPlacement? = { _ in asked += 1; return nil }

        // With the camera settled the pointer is placed without asking the map, on every move.
        hover.cameraSettled(first, heading: 0, pitch: 0)
        for x in stride(from: 150.0, through: 200, by: 5) { hover.move(to: CGPoint(x: x, y: 150), resolve: noMap) }
        await Self.until { hover.label?.dayNumber == 1 && hover.label?.point == middle }
        #expect(hover.label?.dayNumber == 1 && hover.label?.point == middle)
        #expect(asked == 0)

        // The wheel moves the map under the resting pointer: the label goes while it moves and comes
        // back for what is under the pointer once it settles, with no pointer move.
        hover.cameraMoving(MKMapRect(x: first.minX - first.width / 4, y: first.minY, width: first.width * 1.5, height: first.height * 1.5))
        #expect(hover.label == nil)
        hover.cameraSettled(second, heading: 0, pitch: 0)
        #expect(hover.label?.dayNumber == 2 && hover.label?.point == middle)
        // A report of the camera that settled is not a move.
        hover.cameraMoving(second)
        #expect(hover.label?.dayNumber == 2)

        // Another view size: the map is asked once, at the next move, and not again.
        let wider = CGSize(width: 500, height: 300)
        hover.resize(to: wider)
        let placement = try #require(RecallMapScreenPlacement(visible: second, size: wider, heading: 0, pitch: 0))
        for x in stride(from: 240.0, through: 260, by: 5) { hover.move(to: CGPoint(x: x, y: 150)) { _ in asked += 1; return placement } }
        await Self.until { asked == 1 && hover.label?.dayNumber == 2 }
        #expect(asked == 1 && hover.label?.dayNumber == 2)

        // A turned map settles with no placement known: nothing is named until the pointer moves.
        hover.cameraSettled(second, heading: 40, pitch: 0)
        #expect(hover.label == nil)
        hover.end()
    }

    @Test func theLinesStayTheSameMapContentWhenOnlyTheCameraOrThePhotoChanges() async throws {
        let presentation = RecallMapPresentation()
        presentation.recordViewportSize(CGSize(width: 600, height: 400), deferProjection: false)
        let lines: [[GeoCoordinate]] = try (0..<40).map { i in
            try (0..<80).map { j in try GeoCoordinate(latitude: 40 + Double(i) * 0.05 + sin(Double(j)) * 0.002, longitude: 10 + Double(j) * 0.01) }
        }
        let all = lines.flatMap { $0 }
        presentation.fit(all, force: true)
        let step = try #require(presentation.projection?.step)
        // As the map view hands them over: each line's points kept by the presentation, at the zoom's tolerance.
        func content(_ generation: UInt64, overview: Bool = true, shownDay: String = "d1") -> RecallMapLineContent {
            let tolerance = presentation.overviewTolerance(all, key: "trip")
            return RecallMapLineContent(lines.enumerated().map { index, geometry in
                RecallMapLineContent.Source(id: "line:\(index)", points: presentation.mapLine(key: "line:\(index)", geometry: geometry,
                    generation: generation, tolerance: tolerance), dayNumber: index % 3 + 1, dayKey: "d\(index % 3 + 1)",
                    look: index % 2 == 0 ? .link(.photoOrder) : .route(.reviewedHypothesis))
            }, overview: overview, shownDay: shownDay)
        }
        func settle(center: CLLocationCoordinate2D, span: MKCoordinateSpan) async throws {
            presentation.recordCamera(MapCamera(centerCoordinate: center, distance: span.latitudeDelta * 111_000 * 1.9),
                region: MKCoordinateRegion(center: center, span: span))
            // The projection settles a moment after the camera; under load that moment can be long.
            let deadline = Date().addingTimeInterval(5)
            repeat { try await Task.sleep(for: .milliseconds(50)) } while presentation.settlingProjection == nil && Date() < deadline
            presentation.show(presentation.settlingProjection)
        }
        let shown = content(1)
        #expect(shown.lines.count == 40)

        // A pan within the zoom step: the same content, every line the very points already on the map.
        let region = RecallMapStyle.region(all)
        try await settle(center: CLLocationCoordinate2D(latitude: region.center.latitude + region.span.latitudeDelta * 0.08,
            longitude: region.center.longitude + region.span.longitudeDelta * 0.08), span: region.span)
        #expect(presentation.projection?.step == step)
        let panned = content(1)
        #expect(panned == shown)
        #expect(zip(panned.lines, shown.lines).allSatisfy { a, b in
            a.points.withUnsafeBufferPointer { x in b.points.withUnsafeBufferPointer { y in x.baseAddress == y.baseAddress } }
        })
        // Choosing a photo, or any refresh of the trip's data that leaves the lines alone, reads them anew.
        #expect(content(2) == shown)
        #expect(content(3, overview: false) == content(3, overview: false))

        // On the day map choosing another day dims other routes: that is new content.
        #expect(content(3, overview: false, shownDay: "d2") != content(3, overview: false, shownDay: "d1"))
        // A zoom into another step simplifies the lines anew, which is new content too.
        try await settle(center: region.center, span: MKCoordinateSpan(latitudeDelta: region.span.latitudeDelta / 64, longitudeDelta: region.span.longitudeDelta / 64))
        #expect(presentation.projection?.step != step)
        #expect(content(3) != shown)
    }
}
