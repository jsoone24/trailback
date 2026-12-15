import Foundation
import Testing
@testable import JourneyCore

struct RecallMapProjectionTests {
    /// The same walk on every run.
    private struct Steps: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    private func make(_ latitude: Double, _ longitude: Double, span: Double, previous: RecallMapProjection? = nil,
                      width: Double = 960, height: Double = 640) throws -> RecallMapProjection {
        try #require(RecallMapProjection.make(latitude: latitude, longitude: longitude, latitudeSpan: span,
            longitudeSpan: span * 1.5, width: width, height: height, previous: previous))
    }

    @Test func aSmallPanOrZoomLeavesTheProjectionEqual() throws {
        let shown = try make(10.0, 20.0, span: 0.4)
        // A nudge of a hundredth of the screen, and a zoom of two percent.
        #expect(try make(10.004, 20.003, span: 0.4, previous: shown) == shown)
        #expect(try make(10.0, 20.0, span: 0.408, previous: shown) == shown)
        // MapKit's own float noise.
        #expect(try make(10.000000001, 19.999999999, span: 0.4000000001, previous: shown) == shown)
        // A real pan moves the view, and only the view: the layout region, its size and the line step stay.
        let panned = try make(10.06, 20.0, span: 0.4, previous: shown)
        #expect(panned != shown)
        #expect(panned.viewLatitude != shown.viewLatitude)
        #expect(panned.latitude == shown.latitude && panned.longitude == shown.longitude)
        #expect(panned.latitudeSpan == shown.latitudeSpan && panned.width == shown.width && panned.height == shown.height)
        #expect(panned.step == shown.step)
    }

    @Test func theLayoutRegionIsTwoToFourScreensAndItsScaleHoldsThroughAZoomStep() throws {
        let shown = try make(10.0, 20.0, span: 0.3)
        #expect(shown.latitudeSpan == 1 && shown.longitudeSpan == 1)
        // Zooming within the step changes neither the region nor the points per degree it stands for.
        let closer = try make(10.0, 20.0, span: 0.26, previous: shown)
        #expect(closer.latitudeSpan == 1 && closer.width == shown.width && closer.height == shown.height)
        // Points per degree at the middle of the step: within a factor of √2 of the exact scale.
        let exact = 640 / 0.3, taken = shown.height / shown.latitudeSpan
        #expect(taken / exact > 0.7 && taken / exact < 1.42)
        // Past the step, another region.
        let far = try make(10.0, 20.0, span: 0.7, previous: shown)
        #expect(far.latitudeSpan == 2)
        // A view of the whole world stays a valid region.
        let world = try make(0, 0, span: 170, width: 1280, height: 640)
        #expect(world.latitudeSpan <= 180 && world.longitudeSpan <= 360 && abs(world.latitude) <= 80)
    }

    @Test func aCameraRestingOnABoundaryDoesNotFlipBetweenTwoSteps() throws {
        // 0.25° is where the layout region doubles. Zooming back and forth across it keeps the region in use.
        var shown = try make(10.0, 20.0, span: 0.26)
        let region = shown.latitudeSpan
        for span in [0.249, 0.251, 0.246, 0.255, 0.24, 0.26] {
            shown = try make(10.0, 20.0, span: span, previous: shown)
            #expect(shown.latitudeSpan == region)
        }
        // The same for the grid the centers are taken on: a camera halfway between two grid points stays on its own.
        var panned = try make(10.0, 20.0, span: 0.4)
        let center = panned.viewLatitude
        let grid = panned.viewLatitudeSpan / 16
        for offset in [0.49, 0.51, 0.48, 0.55, 0.45] {
            panned = try make(center + grid * offset, 20.0, span: 0.4, previous: panned)
            #expect(panned.viewLatitude == center)
        }
    }

    /// The latitudes at the bottom and top of a screen as MapKit reports it: `center` is the middle of
    /// the screen on the Mercator map, `span` the degrees between its edges. Found by halving.
    private func screenEdges(center: Double, span: Double) -> (south: Double, north: Double) {
        func y(_ latitude: Double) -> Double { asinh(tan(latitude * .pi / 180)) }
        func latitude(_ y: Double) -> Double { atan(sinh(y)) * 180 / .pi }
        var low = 0.0, high = 8.0
        for _ in 0..<80 {
            let half = (low + high) / 2
            if latitude(y(center) + half) - latitude(y(center) - half) < span { low = half } else { high = half }
        }
        return (latitude(y(center) - low), latitude(y(center) + low))
    }

    @Test func theScreenBoxCoversTheScreenAndTheCoreBoxStaysInsideIt() throws {
        // A walk of small pans and zooms, each taken from the projection before it.
        var generator = Steps(state: 0x9E37_79B9_7F4A_7C15)
        var latitude = 35.0, longitude = 20.0, span = 0.5
        var shown: RecallMapProjection?
        for _ in 0..<2_000 {
            latitude = max(-60, min(60, latitude + Double.random(in: -0.3...0.3, using: &generator) * span))
            longitude += Double.random(in: -0.3...0.3, using: &generator) * span
            if longitude > 180 { longitude -= 360 } else if longitude < -180 { longitude += 360 }
            span = max(0.001, min(40, span * Double.random(in: 0.8...1.25, using: &generator)))
            let next = try make(latitude, longitude, span: span, previous: shown)
            shown = next
            let screen = next.screen, core = next.core
            let edges = screenEdges(center: latitude, span: span)
            for (edge, dx) in [(edges.south, -0.5), (edges.south, 0.5), (edges.north, -0.5), (edges.north, 0.5)] {
                var cornerLongitude = longitude + dx * span * 1.5
                if cornerLongitude > 180 { cornerLongitude -= 360 } else if cornerLongitude < -180 { cornerLongitude += 360 }
                #expect(screen.contains(try GeoCoordinate(latitude: edge, longitude: cornerLongitude)))
                var across = abs(core.longitude + dx * core.longitudeSpan - longitude)
                if across > 180 { across = 360 - across }
                #expect(across <= span * 1.5 / 2)
            }
            // The top and the bottom of the core are on screen.
            #expect(core.latitude - core.latitudeSpan / 2 >= edges.south && core.latitude + core.latitudeSpan / 2 <= edges.north)
            // The screen is inside the layout region, with room to pan.
            #expect(abs(latitude - next.latitude) + span / 2 < next.latitudeSpan / 2 || next.latitudeSpan == 160)
        }
    }

    @Test func aContinentWideScreenReachesFurtherTowardTheEquatorThanTowardThePole() throws {
        // 35°–65°N: MapKit reports the Mercator middle (about 52.5°N) as the center, 30° as the span.
        let middle = atan(sinh((asinh(tan(35 * Double.pi / 180)) + asinh(tan(65 * Double.pi / 180))) / 2)) * 180 / .pi
        #expect(abs(middle - 52.47) < 0.01)
        let reported = screenEdges(center: middle, span: 30)
        #expect(abs(reported.south - 35) < 0.001 && abs(reported.north - 65) < 0.001)
        // Wherever the camera is within its steps: zoomed to the top of a span step, off its grid point.
        let step = pow(2, floor(log2(30.0) * 4) / 4)
        for span in [step * 0.98, step * 1.1, step * 1.22] {
            let first = try make(middle, 10, span: span)
            for nudge in [-0.035, 0, 0.035] {
                let center = first.viewLatitude + nudge * first.viewLatitudeSpan
                let shown = try make(center, 10, span: span, previous: first)
                #expect(shown.viewLatitude == first.viewLatitude && shown.viewLatitudeSpan == first.viewLatitudeSpan)
                let edges = screenEdges(center: center, span: span)
                let screen = shown.screen, core = shown.core
                #expect(screen.contains(try GeoCoordinate(latitude: edges.south, longitude: 10)))
                #expect(screen.contains(try GeoCoordinate(latitude: edges.north, longitude: 10)))
                #expect(core.latitude - core.latitudeSpan / 2 >= edges.south)
                #expect(core.latitude + core.latitudeSpan / 2 <= edges.north)
                // The box follows the screen, it is not simply made larger: under a third of the span to spare.
                #expect(edges.south - (screen.latitude - screen.latitudeSpan / 2) < span * 0.3)
                #expect(screen.latitude + screen.latitudeSpan / 2 - edges.north < span * 0.3)
                #expect(core.latitudeSpan > span * 0.6)
            }
        }
        // South of the equator the longer reach is northward.
        let southern = screenEdges(center: -middle, span: 30)
        let mirrored = try make(-middle, 10, span: 30).screen
        #expect(mirrored.contains(try GeoCoordinate(latitude: southern.north, longitude: 10)))
        #expect(mirrored.contains(try GeoCoordinate(latitude: southern.south, longitude: 10)))
        // A street-level screen is the plain box around its center, to well under a metre.
        let street = try make(10.0, 20.0, span: 0.01)
        #expect(abs(street.screen.latitude - street.viewLatitude) < 0.000001)
        #expect(abs(street.screen.latitudeSpan - street.viewLatitudeSpan * 1.36) < 0.000001)
        #expect(abs(street.core.latitudeSpan - street.viewLatitudeSpan * 0.88) < 0.000001)
    }

    @Test func aWindowWrapsAtTheDateLine() throws {
        let window = RecallMapWindow(latitude: 0, longitude: 179.5, latitudeSpan: 2, longitudeSpan: 2)
        #expect(window.contains(try GeoCoordinate(latitude: 0.5, longitude: -179.8)))
        #expect(!window.contains(try GeoCoordinate(latitude: 0.5, longitude: -178)))
        #expect(!window.contains(try GeoCoordinate(latitude: 1.5, longitude: 179.5)))
    }

    @Test func aCameraThatCannotBeReadHasNoProjection() {
        #expect(RecallMapProjection.make(latitude: .nan, longitude: 0, latitudeSpan: 1, longitudeSpan: 1, width: 800, height: 600) == nil)
        #expect(RecallMapProjection.make(latitude: 0, longitude: 0, latitudeSpan: 0, longitudeSpan: 1, width: 800, height: 600) == nil)
        #expect(RecallMapProjection.make(latitude: 0, longitude: 0, latitudeSpan: 1, longitudeSpan: 1, width: 0, height: 600) == nil)
    }
}
