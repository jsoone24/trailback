import Foundation
import Testing
@testable import JourneyCore

/// Where the drawn lines turn at a photo, and where a group stands when its earliest photo is off
/// screen. Synthetic coordinates only.
struct RecallPhotoAnchorsTests {
    private static func point(_ latitude: Double, _ longitude: Double) -> GeoCoordinate {
        try! GeoCoordinate(latitude: latitude, longitude: longitude)
    }
    private static func photo(_ coordinate: GeoCoordinate, minutes: Double) -> TripPhotoMoment {
        TripPhotoMoment(photoID: UUID(), time: TripTests.start.addingTimeInterval(minutes * 60), coordinate: coordinate,
            locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
    }

    @Test func aTurnIsReadAlongTheLineAndJitterIsNone() throws {
        // 10 m a point: an L with 500 m legs turns 90° at its corner photo.
        let a = Self.photo(Self.point(10, 20), minutes: 0), corner = Self.photo(Self.point(10, 20.00456), minutes: 5)
        let b = Self.photo(Self.point(10.0045, 20.00456), minutes: 10)
        let line = [a, corner, b].compactMap(\.coordinate)
        let turns = try RecallPhotoAnchors.turns(lines: [line], photos: [a, corner, b], metresPerPoint: 10)
        #expect(Set(turns.keys) == [a.id, corner.id, b.id])
        #expect(abs((turns[corner.id] ?? 0) - 90) < 1)
        // The line's two ends are tips.
        #expect(turns[a.id] == 180 && turns[b.id] == 180)
        // The same corner split over two lines that continue one another: their joint is no end.
        let split = try RecallPhotoAnchors.turns(lines: [Array(line[0...1]), Array(line[1...2])], photos: [a, corner, b], metresPerPoint: 10)
        #expect(split == turns)
        // Zoomed out to 100 m a point the legs are 5 pt: too short to read a heading.
        #expect(try RecallPhotoAnchors.turns(lines: [line], photos: [a, corner, b], metresPerPoint: 100).isEmpty)
        // A wobble of a few metres along a straight line is no turn.
        let wobble = Self.photo(Self.point(10.00002, 20.00228), minutes: 3)
        let straight = [Self.point(10, 20), wobble.coordinate!, Self.point(10, 20.00456), Self.point(10, 20.0091)]
        #expect(try RecallPhotoAnchors.turns(lines: [straight], photos: [wobble], metresPerPoint: 10).isEmpty)
    }

    @Test func aGroupWhoseEarliestPhotoIsOffScreenStandsOnScreen() throws {
        let screen = RecallMapWindow(latitude: 10, longitude: 20, latitudeSpan: 0.1, longitudeSpan: 0.1)
        let core = RecallMapWindow(latitude: 10, longitude: 20, latitudeSpan: 0.06, longitudeSpan: 0.06)
        let off = Self.photo(Self.point(10, 20.06), minutes: 0), edge = Self.photo(Self.point(10, 20.045), minutes: 5)
        let shown = Self.photo(Self.point(10, 20.029), minutes: 10)
        func anchor(_ photos: [TripPhotoMoment]) throws -> GeoCoordinate? {
            try RecallPhotoAnchors.groups([.init(groups: [RecallPhotoCluster(id: "g", coordinate: photos[0].coordinate!, photos: photos)], cell: 0.1, prefix: "")],
                turns: [:], metresPerPoint: 10, screen: screen, core: core).first?.coordinate
        }
        // Surely on screen first; else the photo nearest the middle; with none on screen, where it was.
        #expect(try anchor([off, edge, shown]) == shown.coordinate)
        #expect(try anchor([off, edge]) == edge.coordinate)
        #expect(try anchor([off]) == off.coordinate)
        // An earliest photo in the band along the edge may be off the screen: a photo surely on it wins.
        #expect(try anchor([edge, shown]) == shown.coordinate)
        #expect(try anchor([edge]) == edge.coordinate)
        // A group whose earliest photo is surely on screen keeps standing there.
        #expect(try anchor([shown, edge]) == shown.coordinate)
    }

    /// The same with the boxes of a real camera: 0.2° of longitude across 900 pt, its right edge at 20.1°.
    @Test func aGroupAcrossTheRealScreenEdgeStandsOnScreen() throws {
        let projection = try #require(RecallMapProjection.make(latitude: 10.008, longitude: 20.0, latitudeSpan: 0.16, longitudeSpan: 0.2,
            width: 900, height: 700))
        let point = 0.2 / 900, edge = 20.1
        let past = Self.photo(Self.point(10.008, edge + 30 * point), minutes: 0)
        let within = Self.photo(Self.point(10.008, edge - 20 * point), minutes: 5)
        let inner = Self.photo(Self.point(10.008, 20.03), minutes: 10)
        // The earliest photo is past the edge, yet inside the box that covers the screen.
        #expect(projection.screen.contains(past.coordinate!) && !projection.core.contains(past.coordinate!))
        func anchor(_ photos: [TripPhotoMoment]) throws -> GeoCoordinate? {
            try RecallPhotoAnchors.groups([.init(groups: [RecallPhotoCluster(id: "g", coordinate: photos[0].coordinate!, photos: photos)], cell: 0.1, prefix: "")],
                turns: [:], metresPerPoint: projection.metresPerPoint, screen: projection.screen, core: projection.core).first?.coordinate
        }
        let shown = try #require(try anchor([past, within, inner]))
        #expect(projection.core.contains(shown) && shown == inner.coordinate)
        // With no photo surely on screen, the one inside the real edge, not the one past it.
        let near = try #require(try anchor([past, within]))
        #expect(near == within.coordinate && near.longitude < edge)
    }
}
