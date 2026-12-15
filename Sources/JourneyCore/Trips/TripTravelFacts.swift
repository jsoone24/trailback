import Foundation

/// What the owner says about a whole trip, kept apart from its name and period so that saving it
/// makes no new trip revision and leaves the analysis as it is. Each save is a new record; the
/// newest one of a trip is in force and the earlier ones stay.
public struct TripTravelFacts: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let tripID: UUID
    /// Modes the owner did not travel by on this trip. No automatic choice infers one of them: the
    /// hop falls back to a road and, where no road fits, to an unknown link. A mode the owner
    /// saves for one hop still wins.
    public let unusedModes: [TravelMode]
    public let createdAt: Date
    public let supersedesID: UUID?
    /// Modes the owner did not travel by on one day of the trip, on top of `unusedModes`. Absent in
    /// records kept before days could have their own.
    public var days: [Day]? = nil

    /// One day's ruled-out modes, by the day's own span: the itinerary's day id names it.
    public struct Day: Codable, Equatable, Sendable {
        public let dayID: String
        public let start: Date
        public let end: Date
        public let unusedModes: [TravelMode]
    }

    /// The modes the owner can rule out, in the order the editor shows them. Walking and driving
    /// are what every hop falls back to, so they cannot be ruled out.
    public static let choices: [TravelMode] = [.rail, .ferry, .flight, .cycling]
}
