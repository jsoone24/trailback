import Foundation

/// A nearby direct service which the station observations rule out. This type
/// carries no geometry, candidate ID or review action.
public struct PhotoRailScheduleConflict: Sendable {
    public let from, to, source, zone: String
    public let firstRecord, lastRecord, departure, arrival: Date
    public var earlySeconds: Double { max(0, firstRecord.timeIntervalSince(departure)) }
    public var lateSeconds: Double { max(0, arrival.timeIntervalSince(lastRecord)) }

    static func compare(feed: GTFSFeed, starts: [PhotoRailStations.Nearby], ends: [PhotoRailStations.Nearby],
                        days: [GTFSServiceDay], window: DateInterval, source: String) throws -> Self? {
        let origins = Dictionary(uniqueKeysWithValues: starts.map { ($0.0.id,$0.0) })
        let destinations = Dictionary(uniqueKeysWithValues: ends.map { ($0.0.id,$0.0) })
        // Two nearby platform IDs are not evidence of interstation travel.
        let common = Set(origins.keys).intersection(destinations.keys)
        guard common.isEmpty else { return nil }
        var best: Self?, bestScore = Double.infinity
        for day in days {
            let epoch = try GTFSServiceClock.instant(day: day, seconds: 0, timeZoneID: feed.timeZoneID)
            let lo = window.start.timeIntervalSince(epoch), hi = window.end.timeIntervalSince(epoch)
            for trip in feed.trips.values.sorted(by: { $0.id < $1.id }) {
                try Task.checkCancellation()
                guard !feed.excludedScheduleTrips.contains(trip.id), feed.isActive(trip.serviceID, day: day),
                      let mode = feed.routes[trip.routeID]?.mode, PhotoRailStations.accepts(mode) else { continue }
                let calls = feed.calls[trip.id] ?? []
                for board in calls where origins[board.stopID] != nil && board.pickup == 0 && !board.approximate {
                    guard let d = board.departure, Double(d) >= lo - 3600, Double(d) < hi else { continue }
                    for exit in calls where destinations[exit.stopID] != nil && exit.dropOff == 0 && !exit.approximate && board.sequence < exit.sequence {
                        guard let a = exit.arrival, a > d, Double(a) > lo, Double(a) <= hi + 3600,
                              let from = origins[board.stopID], let to = destinations[exit.stopID],
                              let fc = from.coordinate, let tc = to.coordinate, GeoMath.distance(fc,tc) > 750 else { continue }
                        let score = max(0,lo-Double(d)) + max(0,Double(a)-hi)
                        // A timetable fits here; a missing shape or intermediate photo is
                        // a different problem and must not be blamed on endpoint times.
                        if score == 0 { return nil }
                        guard score < bestScore else { continue }
                        bestScore = score
                        best = Self(from:from.name,to:to.name,source:source,zone:feed.timeZoneID,
                                    firstRecord:window.start,lastRecord:window.end,
                                    departure:epoch.addingTimeInterval(Double(d)),arrival:epoch.addingTimeInterval(Double(a)))
                    }
                }
            }
        }
        return best
    }
}
