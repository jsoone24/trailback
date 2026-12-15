import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

@Suite struct MapPlaceLabelTests {
    struct Pin: Equatable { let title: String; let count: Int; let latitude: Double; let longitude: Double }

    private func kept(_ pins: [Pin], span: Double = 2, cap: Int = RecallMapPlaceLabels.cap) throws -> [Pin] {
        let projection = try #require(RecallMapProjection.make(latitude: 10, longitude: 20, latitudeSpan: span, longitudeSpan: span,
            width: 1_000, height: 800))
        return RecallMapPlaceLabels.kept(pins, projection: projection, cap: cap, title: \.title, photoCount: \.count,
            coordinate: { try! GeoCoordinate(latitude: $0.latitude, longitude: $0.longitude) })
    }

    @Test func twoNamesAtOneSpotKeepTheBiggerOne() throws {
        let small = Pin(title: "Alpha Square", count: 3, latitude: 10, longitude: 20)
        let big = Pin(title: "Beta Hall", count: 12, latitude: 10.0001, longitude: 20.0001)
        #expect(try kept([small, big]) == [big])
    }

    @Test func farApartNamesBothStayInPhotoCountOrder() throws {
        let west = Pin(title: "West Gate", count: 4, latitude: 10, longitude: 19.5)
        let east = Pin(title: "East Pier", count: 9, latitude: 10, longitude: 20.5)
        #expect(try kept([west, east]) == [east, west])
    }

    @Test func namesStackedOnTopOfEachOtherDoNotOverlap() throws {
        // Two pins straight above each other, closer than a capsule is tall at this zoom.
        let lower = Pin(title: "Lower Market", count: 5, latitude: 10, longitude: 20)
        let upper = Pin(title: "Upper Market", count: 6, latitude: 10.001, longitude: 20)
        let far = Pin(title: "Upper Market", count: 6, latitude: 10.5, longitude: 20)
        #expect(try kept([lower, upper]) == [upper])
        #expect(try kept([lower, far]) == [far, lower])
    }

    @Test func neverMoreThanTheCap() throws {
        // A grid of pins far enough apart that none overlap on a wide view.
        let pins = (0..<10).flatMap { row in (0..<10).map { column in
            Pin(title: "P\(row)-\(column)", count: row * 10 + column, latitude: Double(row) * 14 - 63, longitude: Double(column) * 30 - 135)
        } }
        let shown = try kept(pins, span: 150)
        #expect(shown.count == RecallMapPlaceLabels.cap)
        #expect(try kept(pins, span: 150, cap: 5).count == 5)
        #expect(shown.map(\.count) == shown.map(\.count).sorted(by: >))
    }

    @Test func theSameProjectionKeepsTheSameNames() throws {
        let pins = (0..<30).map { Pin(title: "Spot \($0 % 7)", count: $0 % 4, latitude: 10 + Double($0) * 0.01, longitude: 20) }
        #expect(try kept(pins) == kept(pins.reversed()))
    }

    @Test func namesKeptAtTheZoomedOutEndOfAStepDoNotOverlapOnScreen() throws {
        // The same layout step (longitude level 2) at its zoomed-in and its zoomed-out end.
        let zoomedIn = try #require(RecallMapProjection.make(latitude: 0, longitude: 0, latitudeSpan: 2, longitudeSpan: 2,
            width: 1_000, height: 800))
        let zoomedOut = try #require(RecallMapProjection.make(latitude: 0, longitude: 0, latitudeSpan: 3.9, longitudeSpan: 3.9,
            width: 1_000, height: 800, previous: zoomedIn))
        #expect(zoomedOut.longitudeSpan == zoomedIn.longitudeSpan)
        let label = "West Gate · 4장"
        let width = RecallMapPlaceLabels.estimatedWidth(label) + 2 * RecallMapPlaceLabels.gap
        for (projection, span) in [(zoomedIn, 2.0), (zoomedOut, 3.9)] {
            // On the real screen at this camera, points per degree are the view's width over its exact span.
            let real = projection.viewWidth / span
            for separation in stride(from: 0.5, through: 2.0, by: 0.05) {
                let degrees = width * separation / real
                let pins = [Pin(title: "West Gate", count: 4, latitude: 0, longitude: 0),
                            Pin(title: "West Gate", count: 4, latitude: 0, longitude: degrees)]
                let shown = RecallMapPlaceLabels.kept(pins, projection: projection, title: \.title, photoCount: \.count,
                    coordinate: { try! GeoCoordinate(latitude: $0.latitude, longitude: $0.longitude) })
                if shown.count == 2 { #expect(degrees * real >= width) }
            }
        }
    }
}
