import Foundation
import JourneyCore

/// The keys a trip map keeps its photo estimates and links by (`RecallMapPresentation.estimates`,
/// `connectors`). Each names everything its value is made from and nothing else, so the estimates
/// outlast a change of the map's other data (bus names, landmarks, airports, the hop lines drawn here), and a
/// day's links are never those of a day whose drawn routes differ.
enum RecallMapKeys {
    /// One number for the recorded track the links pass through: every track record's id, time,
    /// position and accuracy. A record corrected or replaced anywhere in the trip changes it.
    static func trackSignature(_ observations: [TrackObservation]) -> Int {
        var hasher = Hasher()
        var count = 0
        for observation in observations where observation.origin.isTrackEvidence {
            hasher.combine(observation.id); hasher.combine(observation.timestamp)
            hasher.combine(observation.coordinate.latitude); hasher.combine(observation.coordinate.longitude)
            hasher.combine(observation.accuracyMeters)
            count += 1
        }
        hasher.combine(count)
        return hasher.finalize()
    }

    /// Where the GPS fusion places each photo: from the photos (`RecallMapPresentation.photoSignature`),
    /// the photos the owner trusts and those nobody could have reached in time.
    static func placements(photos: Int, trusted: Set<UUID>, away: Set<UUID>, modes: PhotoFixFusion.FlightModes = .init()) -> String {
        "photo-placements:\(photos):\(trusted.hashValue):\(away.hashValue):\(modes.hashValue)"
    }

    /// The estimated photos' positions from the placements alone.
    static func estimates(photos: Int, trusted: Set<UUID>, away: Set<UUID>, modes: PhotoFixFusion.FlightModes = .init()) -> String {
        "photo-estimates:\(photos):\(trusted.hashValue):\(away.hashValue):\(modes.hashValue)"
    }

    /// The estimates as they stand on the drawn roads: the placements (so the flights they follow,
    /// `modes`), the photos the roads moved (`moves`) and the lines the estimates stand on (`lines`,
    /// which follow the saved routes and train rides). The connector points are made from these, so a
    /// flight's evidence arriving after the points were made makes them again.
    static func placedEstimates(photos: Int, trusted: Set<UUID>, away: Set<UUID>, moves: Int, lines: Int,
                                modes: PhotoFixFusion.FlightModes = .init()) -> String {
        "placed-estimates:\(photos):\(trusted.hashValue):\(away.hashValue):\(moves):\(lines):\(modes.hashValue)"
    }

    /// The whole trip's points the links pass through: the photos where their pins stand and the
    /// recorded track (`track`, `trackSignature`) between them.
    static func connectorPoints(photos: Int, moves: Int, trusted: Set<UUID>, confirmed: Set<UUID>, placed: String,
                                away: Set<UUID>, track: Int) -> String {
        "connector-points:\(photos):\(moves):\(trusted.hashValue):\(confirmed.hashValue):\(placed):\(away.hashValue):\(track)"
    }

    /// One map's links (`day` nil for the whole trip): the points, the drawn routes they are joined
    /// to (`covers`), the owner's flights and rides, and the days without a flight.
    static func connectors(points: String, day: String?, covers: [RecallConnectorBuilder.Cover], flights: [DateInterval],
                           unconfirmed: [DateInterval], infersFlights: Bool, grounded: [DateInterval], tickets: [FlightTicketLeg] = []) -> String {
        let flightless = grounded.map { "\($0.start.timeIntervalSince1970)-\($0.end.timeIntervalSince1970)" }.joined(separator: ",")
        return "\(points):\(day ?? "all"):\(RecallConnectorBuilder.Cover.key(covers)):\(flights.hashValue):\(unconfirmed.hashValue):\(!infersFlights):\(flightless):\(tickets.hashValue)"
    }
}
