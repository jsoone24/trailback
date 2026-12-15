import Foundation

public struct TripTimeZoneTransition: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(time.timeIntervalSince1970):\(toTimeZoneID)" }
    public let time: Date
    public let fromTimeZoneID: String
    public let toTimeZoneID: String
    public let observationIDs: [UUID]
    public let method: String
}
