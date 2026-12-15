import Foundation
import Testing

@testable import JourneyCore

/// A photo without a position whose text names a station stands at the station, and the photos taken
/// around it are placed from it as from a reading; with no such place, nothing changes.
struct SignPlacementTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private static func at(_ latitude: Double, _ longitude: Double) -> GeoCoordinate { try! GeoCoordinate(latitude: latitude, longitude: longitude) }
    private static func minutes(_ value: Double) -> Date { start.addingTimeInterval(value * 60) }

    @Test func aNamedPlaceStandsItsPhotoAndPlacesItsNeighbours() throws {
        let station = Self.at(10.0000, 20.0000), hotel = Self.at(10.0088, 20.0129)
        func moment(_ id: UUID, _ minute: Double, _ coordinate: GeoCoordinate?) -> TripPhotoMoment {
            TripPhotoMoment(photoID: id, time: Self.minutes(minute), coordinate: coordinate, locationBasis: coordinate == nil ? .unknown : .embedded,
                            clockRevisionID: nil, locationRevisionID: nil)
        }
        let sign = UUID(), after = UUID(), gps = UUID(), early = UUID()
        // An earlier fix five hours before, the sign photo, a photo ten minutes on, and a later fix
        // twenty-five minutes after the sign.
        let photos = [moment(early, -300, Self.at(9.9188, 19.9329)), moment(sign, 0, nil), moment(after, 10, nil), moment(gps, 25, hotel)]
        var modes = PhotoFixFusion.FlightModes()
        let before = PhotoFixFusion.anchoredPlacements(photos, modes: modes) { _ in nil }
        #expect(before[sign] == nil && before[after] == nil)
        modes.namedPlaces = [sign: station]
        let placed = PhotoFixFusion.anchoredPlacements(photos, modes: modes) { _ in nil }
        #expect(placed[sign]?.coordinate == station)
        let neighbour = try #require(placed[after])
        #expect(GeoMath.distance(neighbour.coordinate, station) < GeoMath.distance(station, hotel))
        #expect(GeoMath.distance(neighbour.coordinate, hotel) < GeoMath.distance(station, hotel))
        // The owner's own choice of the photo wins over its text.
        let trusted = PhotoFixFusion.anchoredPlacements(photos, trusted: [sign], modes: modes) { _ in nil }
        #expect(trusted[sign] == nil)
    }
}
