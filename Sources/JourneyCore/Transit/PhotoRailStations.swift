import Foundation

/// Latitude narrows the search; great-circle distance makes the final decision
/// even at a pole or across the antimeridian.
struct PhotoRailStations {
    typealias Nearby = (GTFSStop, Double)
    private struct Entry {
        let stop: GTFSStop
        let latitude: Double
        let boarding, alighting: Bool
    }
    private let entries: [Entry]
    private let parentNames: [String: String]
    private let stationCoordinates: [String: GeoCoordinate]
    let maxClock: Int

    static func accepts(_ mode: TransitMode) -> Bool {
        [.rail, .metro, .tram, .monorail].contains(mode)
    }

    init(_ feed: GTFSFeed) throws {
        parentNames = feed.stops.filter { $0.value.locationType == 1 }.mapValues(\.name)
        var boards = Set<String>(), exits = Set<String>(), clock = 0
        for trip in feed.trips.values {
            try Task.checkCancellation()
            guard !feed.excludedScheduleTrips.contains(trip.id), let route = feed.routes[trip.routeID], Self.accepts(route.mode) else { continue }
            for call in feed.calls[trip.id] ?? [] {
                if let t = call.departure, call.pickup == 0 { boards.insert(call.stopID); clock = max(clock,t) }
                if let t = call.arrival, call.dropOff == 0 { exits.insert(call.stopID); clock = max(clock,t) }
            }
        }
        entries = boards.union(exits).compactMap { id in
            guard let stop = feed.stops[id], let coordinate = stop.coordinate else { return nil }
            return Entry(stop: stop, latitude: coordinate.latitude, boarding: boards.contains(id), alighting: exits.contains(id))
        }.sorted { $0.latitude < $1.latitude }
        var coordinates = [String: GeoCoordinate]()
        for entry in entries.sorted(by: { $0.stop.id < $1.stop.id }) {
            let key = entry.stop.parentStation ?? entry.stop.id
            if coordinates[key] == nil { coordinates[key] = feed.stops[key]?.coordinate ?? entry.stop.coordinate }
        }
        stationCoordinates = coordinates
        maxClock = clock
    }

    func nearby(_ point: TrackObservation, boarding: Bool) -> [Nearby] {
        let latitude = point.coordinate.latitude
        // 0.01 degrees is more than 750 m in latitude anywhere on this sphere.
        var low = 0, high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if entries[mid].latitude < latitude - 0.01 { low = mid + 1 } else { high = mid }
        }
        var result: [Nearby] = []
        for entry in entries[low...] {
            if entry.latitude > latitude + 0.01 { break }
            guard boarding ? entry.boarding : entry.alighting, let coordinate = entry.stop.coordinate else { continue }
            let d = GeoMath.distance(coordinate, point.coordinate)
            if d + (point.accuracyMeters ?? 0) <= 750 { result.append((entry.stop, d)) }
        }
        return Array(result.sorted { ($0.1,$0.0.id) < ($1.1,$1.0.id) }.prefix(4))
    }

    /// Geography only: every observation must be near one unambiguous station.
    /// No interpolation between photos, schedule matching, or station visit is implied.
    func commonStation(_ points: [TrackObservation]) throws -> (name: String, count: Int, distance: Double, stationID: String, coordinate: GeoCoordinate)? {
        guard points.count >= 2, let first = points.first, let last = points.last,
              first.timestamp < last.timestamp, last.timestamp.timeIntervalSince(first.timestamp) <= 1800,
              first.origin == .photoGPS, last.origin == .photoGPS,
              let firstID = first.recallPhotoID, let lastID = last.recallPhotoID, firstID != lastID else { return nil }
        var stationID: String?, stationName = "", farthest = 0.0, photos = Set<UUID>()
        for point in points {
            try Task.checkCancellation()
            let error = point.accuracyMeters ?? 0
            guard point.origin == .photoGPS || point.origin.isTrackEvidence, error.isFinite, (0...300).contains(error) else { return nil }
            if let id = point.recallPhotoID { photos.insert(id) }
            let lat = point.coordinate.latitude
            var low = 0, high = entries.count
            while low < high {
                let mid = (low + high) / 2
                if entries[mid].latitude < lat - 0.006 { low = mid + 1 } else { high = mid }
            }
            var nearbyID: String?, closest = Double.infinity, chosenName = ""
            for entry in entries[low...] {
                if entry.latitude > lat + 0.006 { break }
                guard let coord = entry.stop.coordinate else { continue }
                let distance = GeoMath.distance(point.coordinate, coord)
                // A second station within the uncertainty range makes the name ambiguous.
                // Use the position itself and avoid expanding a weak fix into a positive match.
                guard distance <= 300 + error else { continue }
                let key = entry.stop.parentStation ?? entry.stop.id
                if let other = nearbyID, other != key { return nil }
                nearbyID = key
                if distance < closest {
                    closest = distance
                    chosenName = parentNames[key] ?? entry.stop.name
                }
            }
            guard let nearbyID, closest + error <= 300, stationID == nil || stationID == nearbyID else { return nil }
            stationID = nearbyID; stationName = chosenName; farthest = max(farthest, closest)
        }
        guard let stationID, let coordinate = stationCoordinates[stationID] else { return nil }
        return (stationName, photos.count, farthest, stationID, coordinate)
    }

    /// The first boarding vicinity and last alighting vicinity in chronological order.
    /// Never discard a contradictory recording inside this bracket to find a better train.
    func observedWindow(_ points: [TrackObservation]) -> ClosedRange<Int>? {
        guard let start = points.indices.first(where: { !nearby(points[$0], boarding: true).isEmpty }),
              let end = points.indices.reversed().first(where: { !nearby(points[$0], boarding: false).isEmpty }),
              start < end else { return nil }
        let boards = nearby(points[start], boarding: true), exits = nearby(points[end], boarding: false)
        guard boards.contains(where: { board in exits.contains { $0.0.id != board.0.id } }) else { return nil }
        return start...end
    }
}
