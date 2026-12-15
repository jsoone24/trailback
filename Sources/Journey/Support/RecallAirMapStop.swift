import Foundation
import JourneyCore

/// An airport reference point, not the location of the person or an aircraft.
struct RecallAirMapStop: Identifiable {
    struct Visit: Identifiable {
        let leg: RecallAirLegCandidate
        let departing: Bool
        var time: Date { departing ? leg.start : leg.end }
        var id: String { leg.id + (departing ? ":from" : ":to") }
    }
    let airport: AirportPlace
    var visits: [Visit]
    var id: String { airport.id }

    static func visible(_ legs: [RecallAirLegCandidate], days: RecallMapDayScope, through cursor: Date?) -> [Self] {
        var stops: [String: Self] = [:]
        for leg in legs where cursor.map({ leg.end <= $0 }) ?? true {
            for departing in [true, false] {
                let visit = Visit(leg: leg, departing: departing)
                guard days.contains(visit.time) else { continue }
                let airport = departing ? leg.from : leg.to
                stops[airport.id, default: Self(airport: airport, visits: [])].visits.append(visit)
            }
        }
        return stops.values.map { stop in
            Self(airport: stop.airport, visits: stop.visits.sorted { ($0.time, $0.id) < ($1.time, $1.id) })
        }.sorted { $0.id < $1.id }
    }
}
