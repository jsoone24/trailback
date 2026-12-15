import Foundation

extension PhotoRailWindow {
    /// Join reachable stops, not every pair of scheduled trains in the feed.
    /// A result contains two source shapes. No transfer walk is reconstructed.
    static func transferCandidates(feed: GTFSFeed, points: [TrackObservation], starts: [PhotoRailStations.Nearby],
                                   ends: [PhotoRailStations.Nearby], days: [GTFSServiceDay], intervals: [DateInterval]?,
                                   matchingID: String?) throws -> [Candidate] {
        guard let a = points.first, let b = points.last,
              Set(feed.trips.values.map(\.routeID).filter { feed.routes[$0].map { PhotoRailStations.accepts($0.mode) } == true }).count > 1 else { return [] }
        let window = DateInterval(start: a.timestamp, end: b.timestamp)
        var found = [Candidate]()
        for day in days {
            let zero = try GTFSServiceClock.instant(day: day, seconds: 0, timeZoneID: feed.timeZoneID)
            let lower = a.timestamp.timeIntervalSince(zero), upper = b.timestamp.timeIntervalSince(zero)
            let startIDs = Set(starts.map { $0.0.id }), endIDs = Set(ends.map { $0.0.id })
            // Endpoint -> interchange -> operating trips, honoring call order and boarding restrictions.
            var first: [String: [String: Set<String>]] = [:], second = first
            for trip in feed.trips.values {
                try Task.checkCancellation()
                guard !feed.excludedScheduleTrips.contains(trip.id), feed.isActive(trip.serviceID, day: day),
                      let mode = feed.routes[trip.routeID]?.mode, PhotoRailStations.accepts(mode) else { continue }
                let calls = feed.calls[trip.id] ?? []
                var origins = Set<String>()
                for call in calls {
                    if call.dropOff == 0, let t = call.arrival, (lower...upper).contains(Double(t)) {
                        for id in origins where id != call.stopID { first[id, default: [:]][call.stopID, default: []].insert(trip.id) }
                    }
                    if startIDs.contains(call.stopID), call.pickup == 0, let t = call.departure, (lower...upper).contains(Double(t)) { origins.insert(call.stopID) }
                }
                var destinations = Set<String>()
                for call in calls.reversed() {
                    if call.pickup == 0, let t = call.departure, (lower...upper).contains(Double(t)) {
                        for id in destinations where id != call.stopID { second[id, default: [:]][call.stopID, default: []].insert(trip.id) }
                    }
                    if endIDs.contains(call.stopID), call.dropOff == 0, let t = call.arrival, (lower...upper).contains(Double(t)) { destinations.insert(call.stopID) }
                }
            }
            for (from, d1) in starts { for (to, d2) in ends where from.id != to.id {
                guard let left = first[from.id], let right = second[to.id], let fc = from.coordinate, let tc = to.coordinate else { continue }
                for via in Set(left.keys).intersection(right.keys).sorted() {
                    guard let stop = feed.stops[via], let vc = stop.coordinate else { continue }
                    let incoming = try feed.scheduledLegs(from: from.id, to: via, day: day, limit: 1000, departureWindow: window, arrivalWindow: window, includeOrderedGeometry: true, tripIDs: left[via])
                    let outgoing = try feed.scheduledLegs(from: via, to: to.id, day: day, limit: 1000, departureWindow: window, arrivalWindow: window, includeOrderedGeometry: true, tripIDs: right[via])
                    for l in incoming { for r in outgoing where l.routeID != r.routeID && l.arrival <= r.departure {
                        try Task.checkCancellation()
                        let id = Candidate.key(day: day.value, legs: [l, r])
                        guard matchingID == nil || matchingID == id,
                              intervals?.contains(where: { i in [l,r].contains { $0.departure < i.end && $0.arrival > i.start } }) ?? true,
                              let connection = feed.connection(arriving: l, departing: r),
                              l.departure < l.arrival, r.departure < r.arrival,
                              shaped(l, fc, vc), shaped(r, vc, tc) else { continue }
                        let before = l.departure.timeIntervalSince(a.timestamp), after = b.timestamp.timeIntervalSince(r.arrival)
                        guard max(0,d1-(a.accuracyMeters ?? 0)) <= RoadRouter.maximumWalkingMetersPerSecond * before + 1,
                              max(0,d2-(b.accuracyMeters ?? 0)) <= RoadRouter.maximumWalkingMetersPerSecond * after + 1 else { continue }
                        func near(_ p: TrackObservation, _ coord: GeoCoordinate, _ seconds: Double) -> Bool {
                            let d = GeoMath.distance(p.coordinate, coord), error = p.accuracyMeters ?? 0
                            return d + error <= 750 && max(0, d - error) <= RoadRouter.maximumDrivingMetersPerSecond * seconds + 1
                        }
                        let fits = points.allSatisfy { p in
                            if p.timestamp <= l.departure { return near(p, fc, l.departure.timeIntervalSince(p.timestamp)) }
                            if p.timestamp >= r.arrival { return near(p, tc, p.timestamp.timeIntervalSince(r.arrival)) }
                            if p.timestamp >= l.arrival && p.timestamp <= r.departure {
                                return near(p, vc, min(p.timestamp.timeIntervalSince(l.arrival), r.departure.timeIntervalSince(p.timestamp)))
                            }
                            return true
                        }
                        guard fits else { continue }
                        var aligned = true
                        for leg in [l,r] {
                            let inside = points.filter { $0.timestamp >= leg.departure && $0.timestamp <= leg.arrival }
                            if inside.isEmpty { continue }
                            let option = TransitRouteOption(id: UUID(), legs: [leg], transferMinimumSeconds: nil, startDistanceMeters: nil, endDistanceMeters: nil, startTimeErrorSeconds: 0, endTimeErrorSeconds: 0, fitsEndpointConstraints: false, assumptions: [])
                            if try !TransitShapeObservationMatch.fits(points: inside, option: option, radius: 750, tolerance: 0) || !feed.matchesScheduledPortions(inside, leg: leg) { aligned = false; break }
                        }
                        guard aligned else { continue }
                        found.append(Candidate(id: id, serviceDay: day.value, leg: l, from: from.name, to: to.name, route: [l,r].map { feed.routes[$0.routeID]?.name ?? $0.routeID }.joined(separator: " → "), before: before, after: after, startMeters: d1, endMeters: d2, onward: r, interchange: stop.name, minimumTransferSeconds: connection.minimumSeconds))
                        // Bound retained shapes even on frequent urban services.
                        if found.count > 64 { found = Array(found.sorted(by: preferred).prefix(32)) }
                    } }
                }
            } }
        }
        return Array(found.sorted(by: preferred).prefix(32))
    }
    private static func preferred(_ a: Candidate, _ b: Candidate) -> Bool {
        (a.lastLeg.arrival, a.leg.departure, a.id) < (b.lastLeg.arrival, b.leg.departure, b.id)
    }
    private static func shaped(_ leg: GTFSScheduledLeg, _ a: GeoCoordinate, _ b: GeoCoordinate) -> Bool {
        guard let shape = leg.geometry, shape.count >= 2, let start = shape.first, let end = shape.last else { return false }
        return GeoMath.distance(start, a) <= 750 && GeoMath.distance(end, b) <= 750
    }
}
