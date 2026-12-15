import Foundation

public struct AirportPlace: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let iata: String?
    public let name: String
    public let coordinate: GeoCoordinate
    public let country: String
    public let type: String
    public let scheduledService: Bool
    /// The aerodrome's area from the offline place store, when a recalculation found it; older records and
    /// the bundled catalog have none, and then the reference point alone places the airport.
    public var footprint: [E7Part]? = nil
    /// Its names in the place store (Korean, English, local), when a recalculation found it.
    public var names: OfflineNames? = nil
    /// The name the itinerary shows: the place store's name in the app's language, else its own (local)
    /// name, else the catalog's.
    public var displayName: String { names?.shown ?? name }
    /// The airport's own (local) name to read beside `displayName`, when that is one of the place store's
    /// names for it (`OfflineNames.original`); nil beside the catalog's name.
    public var originalName: String? { names?.original(beside: displayName) }
}
