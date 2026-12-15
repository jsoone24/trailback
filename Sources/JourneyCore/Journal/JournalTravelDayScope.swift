import Foundation

/// Frozen editorial collection scope, independent of a camera's recording clock.
public struct JournalTravelDayScope: Codable, Equatable, Sendable {
    public let interval: DateInterval
    public let localDate: String
    public let initialTimeZoneID: String
    public let transitions: [TripTimeZoneTransition]
}
