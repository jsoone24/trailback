import Testing
@testable import JourneyCore

struct GeoPlaceFootprintTests {
    @Test func concaveFootprintUsesNearestEdgeNotFirstVertexOrBoundingBox() throws {
        func pt(_ x: Double, _ y: Double) throws -> GeoCoordinate { try .init(latitude: y, longitude: x) }
        let ring = try [pt(0,0), pt(0.008,0), pt(0.008,0.002), pt(0.002,0.002), pt(0.002,0.008), pt(0,0.008), pt(0,0)]
        let inside = try pt(0.007,0.001)
        #expect(GeoMath.distance(inside,ring[0]) > 700)
        #expect(GeoMath.distanceToPlaceFootprint(inside,ring: ring) == 0)
        let notch = try #require(GeoMath.distanceToPlaceFootprint(pt(0.004,0.003),ring: ring))
        #expect((110...113).contains(notch))
        #expect(GeoMath.distanceToPlaceFootprint(inside,ring: Array(ring.dropLast())) == nil)
    }
    @Test func compactPlaceCanCrossDateLine() throws {
        let ring = try [(179.998,70.0),(-179.998,70.0),(-179.998,70.002),(179.998,70.002),(179.998,70.0)]
            .map { try GeoCoordinate(latitude: $0.1, longitude: $0.0) }
        #expect(try GeoMath.distanceToPlaceFootprint(.init(latitude:70.001,longitude:-180),ring:ring) == 0)
        let outside = try #require(GeoMath.distanceToPlaceFootprint(.init(latitude:70.003,longitude:180),ring:ring))
        #expect((110...113).contains(outside))
    }
}
