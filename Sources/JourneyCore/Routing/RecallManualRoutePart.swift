import Foundation

/// One ordered user-drawn stroke. No timestamp or observed location is implied.
public struct RecallManualRoutePart: Codable, Equatable, Sendable {
    public struct TaxiReference: Codable, Equatable, Sendable {
        public let airport: String
        public let wayID: Int64

        public init(airport: String, wayID: Int64) {
            self.airport = airport
            self.wayID = wayID
        }

        public static let attribution = "© OpenStreetMap contributors"
        public static let licenseURL = "https://www.openstreetmap.org/copyright"

        var isValid: Bool {
            wayID > 0 && airport.utf8.count == 3 && airport.utf8.allSatisfy { (65...90).contains($0) }
        }
    }

    public static let maximumCount = 16
    public let mode: TravelMode
    public let geometry: [GeoCoordinate]
    /// A centerline that the user chose for a ground-movement drawing.
    public let taxiReference: TaxiReference?

    public init(mode: TravelMode, geometry: [GeoCoordinate], taxiReference: TaxiReference? = nil) {
        self.mode = mode
        self.geometry = geometry
        self.taxiReference = taxiReference
    }
}
