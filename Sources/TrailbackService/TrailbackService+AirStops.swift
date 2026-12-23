import Foundation
import JourneyCore

extension TrailbackService {
    /// The airports the trip's flights left from or reached, with each visit's flight (`RecallAirMapStop.visible`): pins at the airport's
    /// reference point, not where the traveller or an aircraft was.
    func airStops(_ input: AirStopsParams) async throws -> AirStopsResult {
        let trip = try await loadTrip(input.tripID, reloading: false)
        let day = try input.day.map { try self.day($0, of: trip) }
        let fallback = trip.presentation.workspace.revision.trip.timeZoneID
        var stops: [String: (airport: AirportPlace, visits: [AirStopVisit])] = [:]
        for leg in trip.airLegs {
            for departing in [true, false] {
                let time = departing ? leg.start : leg.end
                if let day, !day.contains(time) { continue }
                let airport = departing ? leg.from : leg.to
                let zone = trip.days.first { $0.contains(time) }?.timeZoneID(at: time, fallback: fallback) ?? fallback
                let visit = AirStopVisit(legID: leg.id, from: leg.from.iata ?? leg.from.name, to: leg.to.iata ?? leg.to.name,
                                         departing: departing, time: time, localTime: Self.clock(time, zone: zone),
                                         observationCount: leg.observationIDs.count, conflicting: !leg.conflictingSamples.isEmpty)
                stops[airport.id, default: (airport, [])].visits.append(visit)
            }
        }
        return AirStopsResult(tripID: input.tripID, stops: stops.values.map { stop in
            AirStop(id: stop.airport.id, name: stop.airport.name, iata: stop.airport.iata, latitude: stop.airport.coordinate.latitude,
                    longitude: stop.airport.coordinate.longitude, visits: stop.visits.sorted { ($0.time, $0.legID) < ($1.time, $1.legID) })
        }.sorted { $0.id < $1.id })
    }
}
