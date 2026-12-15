import Foundation

/// Bounded schedule/shape reader. Unsupported flexible/frequency trips remain catalogued, never fixed-time rides.
public enum GTFSReader {
    public static func parse(_ files: [String: Data]) throws -> GTFSFeed {
        guard files.values.reduce(0, { $0 + $1.count }) <= 128 * 1024 * 1024 else { throw LibraryError.temporal("Choose a GTFS extract no larger than 128 MiB in total.") }
        func rows(_ file: String, _ required: [String], optional: Bool = false) throws -> [GTFSRow] {
            guard let data = files[file] else {
                if optional { return [] }
                throw LibraryError.temporal("GTFS is missing \(file).")
            }
            let table = try GTFSTable.parse(data)
            guard Set(required).isSubset(of: Set(table.fields)) else { throw LibraryError.temporal("GTFS \(file) is missing required columns: \(required.joined(separator: ", ")).") }
            return table.rows.enumerated().map { GTFSRow(values: $0.element, source: "\(file):\($0.offset + 2)") }
        }
        let info = try rows("feed_info.txt", [], optional: true)
        guard files["feed_info.txt"] == nil || info.count == 1 else { throw LibraryError.temporal(String(localized: "시간표 발행 정보는 한 행이어야 합니다.")) }
        let firstDay = try info.first?["feed_start_date"].map { try GTFSServiceDay($0).value }
        let lastDay = try info.first?["feed_end_date"].map { try GTFSServiceDay($0).value }
        if let firstDay, let lastDay, firstDay > lastDay { throw LibraryError.temporal(String(localized: "시간표 발행 기간의 시작과 끝을 확인하세요.")) }
        let agencies = try rows("agency.txt", ["agency_name", "agency_url", "agency_timezone"])
        let zones = Set(try agencies.map { try $0.required("agency_timezone") })
        guard zones.count == 1, let zone = zones.first, TimeZone(identifier: zone) != nil else { throw LibraryError.temporal("GTFS agencies must share a valid timezone.") }
        let agencyIDs = try agencies.map { row in
            _ = try row.required("agency_name"); _ = try row.required("agency_url")
            return agencies.count == 1 ? (row["agency_id"] ?? "") : try row.required("agency_id")
        }
        guard Set(agencyIDs).count == agencyIDs.count else { throw LibraryError.temporal("GTFS agency IDs must be unique.") }
        var stops: [String: GTFSStop] = [:]
        for row in try rows("stops.txt", ["stop_id", "stop_name"]) {
            let id = try row.required("stop_id"), type = try row.integer("location_type", default: 0)
            guard stops[id] == nil, (0...4).contains(type) else { throw row.invalid("Duplicate stop ID or unsupported location_type") }
            let coordinate = try row.coordinate(lat: "stop_lat", lon: "stop_lon")
            if type <= 1, coordinate == nil { throw row.invalid("Stop/station coordinates are required") }
            stops[id] = GTFSStop(id: id, name: try row.required("stop_name"), coordinate: coordinate, parentStation: row["parent_station"], locationType: type)
        }
        for stop in stops.values {
            if let parent = stop.parentStation, stops[parent] == nil || parent == stop.id { throw LibraryError.temporal("GTFS stop \(stop.id) references an invalid parent station.") }
        }
        var routes: [String: GTFSRoute] = [:]
        for row in try rows("routes.txt", ["route_id", "route_type"]) {
            let id = try row.required("route_id"), type = try row.integer("route_type")
            guard routes[id] == nil, type >= 0, row["agency_id"].map({ agencyIDs.contains($0) }) ?? (agencyIDs.count == 1) else { throw row.invalid("Duplicate route, invalid type or agency reference") }
            guard let name = row["route_short_name"] ?? row["route_long_name"] else { throw row.invalid("Route name is required") }
            routes[id] = GTFSRoute(id: id, name: name, type: type)
        }
        var calendars: [String: GTFSCalendar] = [:]
        let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        for row in try rows("calendar.txt", ["service_id", "start_date", "end_date"] + weekdays, optional: true) {
            let id = try row.required("service_id"), first = try GTFSServiceDay(row.required("start_date")), last = try GTFSServiceDay(row.required("end_date"))
            guard calendars[id] == nil, first.value <= last.value else { throw row.invalid("Duplicate service ID or reversed date range") }
            var active = Set<Int>()
            for (index, key) in weekdays.enumerated() {
                let bit = try row.integer(key)
                guard bit == 0 || bit == 1 else { throw row.invalid("Weekday values must be 0 or 1") }
                if bit == 1 { active.insert(index + 1) }
            }
            calendars[id] = GTFSCalendar(weekdays: active, firstDay: first.value, lastDay: last.value)
        }
        var exceptions: [String: [String: Bool]] = [:]
        for row in try rows("calendar_dates.txt", ["service_id", "date", "exception_type"], optional: true) {
            let id = try row.required("service_id"), date = try GTFSServiceDay(row.required("date")), type = try row.integer("exception_type")
            guard (type == 1 || type == 2), exceptions[id]?[date.value] == nil else { throw row.invalid("Invalid/duplicate service exception") }
            exceptions[id, default: [:]][date.value] = type == 1
        }
        guard files["calendar.txt"] != nil || files["calendar_dates.txt"] != nil else { throw LibraryError.temporal("GTFS needs calendar.txt or calendar_dates.txt; service days are never guessed.") }
        var shapes: [String: [GTFSShapePoint]] = [:]
        for row in try rows("shapes.txt", ["shape_id", "shape_pt_lat", "shape_pt_lon", "shape_pt_sequence"], optional: true) {
            let id = try row.required("shape_id"), sequence = try row.integer("shape_pt_sequence")
            guard sequence >= 0, let coordinate = try row.coordinate(lat: "shape_pt_lat", lon: "shape_pt_lon") else { throw row.invalid("Shape point needs coordinates and a nonnegative sequence") }
            shapes[id, default: []].append(GTFSShapePoint(sequence: sequence, coordinate: coordinate, distance: try row.nonnegative("shape_dist_traveled")))
        }
        for id in shapes.keys {
            shapes[id]?.sort { $0.sequence < $1.sequence }
            let points = shapes[id] ?? []
            guard Set(points.map(\.sequence)).count == points.count else { throw LibraryError.temporal("GTFS shape \(id) has duplicate sequence numbers.") }
            try increasing(points.compactMap(\.distance), source: "shape \(id)")
        }
        var trips: [String: GTFSTrip] = [:]
        for row in try rows("trips.txt", ["trip_id", "route_id", "service_id"]) {
            let id = try row.required("trip_id"), route = try row.required("route_id"), service = try row.required("service_id"), shape = row["shape_id"]
            guard trips[id] == nil, routes[route] != nil, calendars[service] != nil || exceptions[service] != nil,
                  shape.map({ shapes[$0] != nil }) ?? true else { throw row.invalid("Duplicate trip or missing route/service/shape reference") }
            trips[id] = GTFSTrip(id: id, routeID: route, serviceID: service, shapeID: shape, headsign: row["trip_headsign"] ?? "")
        }
        var calls: [String: [GTFSCall]] = [:], excluded = Set<String>(), warnings: [String] = []
        for row in try rows("stop_times.txt", ["trip_id", "stop_sequence"]) {
            let tripID = try row.required("trip_id")
            guard trips[tripID] != nil else { throw row.invalid("Missing trip reference") }
            if ["location_group_id", "location_id", "start_pickup_drop_off_window", "end_pickup_drop_off_window"].contains(where: { row[$0] != nil }) {
                excluded.insert(tripID); continue
            }
            let stopID = try row.required("stop_id"), sequence = try row.integer("stop_sequence")
            let arrival = try row["arrival_time"].map(GTFSServiceClock.seconds), departure = try row["departure_time"].map(GTFSServiceClock.seconds)
            let pickup = try row.integer("pickup_type", default: 0), dropOff = try row.integer("drop_off_type", default: 0), timepoint = try row.integer("timepoint", default: 1)
            guard stops[stopID] != nil, sequence >= 0, (0...3).contains(pickup), (0...3).contains(dropOff), (0...1).contains(timepoint),
                  (arrival == nil) == (departure == nil), arrival.map({ $0 <= (departure ?? $0) }) ?? true else { throw row.invalid("Invalid stop/time/boarding fields") }
            calls[tripID, default: []].append(GTFSCall(tripID: tripID, stopID: stopID, sequence: sequence, arrival: arrival, departure: departure,
                shapeDistance: try row.nonnegative("shape_dist_traveled"), pickup: pickup, dropOff: dropOff, approximate: timepoint == 0))
        }
        for id in trips.keys {
            calls[id]?.sort { $0.sequence < $1.sequence }
            let times = calls[id] ?? []
            guard Set(times.map(\.sequence)).count == times.count else { throw LibraryError.temporal("GTFS trip \(id) has duplicate stop_sequence values.") }
            let seconds = times.flatMap { [$0.arrival, $0.departure].compactMap { $0 } }.map(Double.init)
            try increasing(seconds, source: "stop times for \(id)")
            try increasing(times.compactMap(\.shapeDistance), source: "stop distances for \(id)")
            if times.count < 2 || times.first?.departure == nil || times.last?.arrival == nil { excluded.insert(id) }
        }
        for row in try rows("frequencies.txt", ["trip_id", "start_time", "end_time", "headway_secs"], optional: true) {
            let id = try row.required("trip_id"), start = try GTFSServiceClock.seconds(row.required("start_time")), end = try GTFSServiceClock.seconds(row.required("end_time"))
            guard trips[id] != nil, start < end, try row.integer("headway_secs") > 0 else { throw row.invalid("Invalid frequency or trip reference") }
            excluded.insert(id)
        }
        if !excluded.isEmpty { warnings.append("\(excluded.count) trips have frequency/flexible/incomplete endpoint times and are not expanded into fixed-time candidates.") }
        if routes.values.contains(where: { $0.mode == .unknown }) { warnings.append("Unsupported route_type values remain unknown; no transport mode is guessed.") }
        var transfers: [GTFSTransfer] = []
        for row in try rows("transfers.txt", ["transfer_type"], optional: true) {
            let type = try row.integer("transfer_type", default: 0), from = row["from_stop_id"], to = row["to_stop_id"]
            let fromTrip = row["from_trip_id"], toTrip = row["to_trip_id"], fromRoute = row["from_route_id"], toRoute = row["to_route_id"]
            let minimum = try row["min_transfer_time"].map { _ in try row.integer("min_transfer_time") }
            guard (0...5).contains(type), minimum.map({ $0 >= 0 }) ?? true, type != 2 || minimum != nil,
                  type > 3 || (from != nil && to != nil), type < 4 || (fromTrip != nil && toTrip != nil),
                  from.map({ stops[$0] != nil }) ?? true, to.map({ stops[$0] != nil }) ?? true,
                  fromTrip.map({ trips[$0] != nil }) ?? true, toTrip.map({ trips[$0] != nil }) ?? true,
                  fromRoute.map({ routes[$0] != nil }) ?? true, toRoute.map({ routes[$0] != nil }) ?? true,
                  fromTrip.flatMap({ trips[$0]?.routeID }).map({ fromRoute == nil || $0 == fromRoute }) ?? true,
                  toTrip.flatMap({ trips[$0]?.routeID }).map({ toRoute == nil || $0 == toRoute }) ?? true else { throw row.invalid("Invalid transfer references, type or minimum time") }
            transfers.append(GTFSTransfer(fromStop: from, toStop: to, fromRoute: fromRoute, toRoute: toRoute, fromTrip: fromTrip, toTrip: toTrip, type: type, minimumSeconds: minimum))
        }
        if transfers.contains(where: { $0.type >= 4 }) { warnings.append("Linked/in-seat transfer rules are retained but not reconstructed as ordinary connections.") }
        return GTFSFeed(timeZoneID: zone, stops: stops, routes: routes, trips: trips, calls: calls, shapes: shapes, calendars: calendars, exceptions: exceptions, excludedScheduleTrips: excluded, warnings: warnings, transfers: transfers, firstPublishedDay: firstDay, lastPublishedDay: lastDay)
    }
    private static func increasing(_ values: [Double], source: String) throws {
        guard zip(values, values.dropFirst()).allSatisfy({ $0 <= $1 }) else { throw LibraryError.temporal("GTFS \(source) decreases; sequence is not reinterpreted as reverse travel.") }
    }
}

private struct GTFSRow {
    let values: [String: String]
    let source: String
    subscript(_ key: String) -> String? { values[key].flatMap { $0.isEmpty ? nil : $0 } }
    func invalid(_ message: String) -> LibraryError { .temporal("\(source): \(message).") }
    func required(_ key: String) throws -> String {
        guard let value = self[key] else { throw invalid("Missing \(key)") }
        return value
    }
    func integer(_ key: String, default fallback: Int? = nil) throws -> Int {
        guard let text = self[key] else {
            if let fallback { return fallback }
            throw invalid("Missing \(key)")
        }
        guard let value = Int(text) else { throw invalid("Invalid integer \(key)") }
        return value
    }
    func nonnegative(_ key: String) throws -> Double? {
        guard let text = self[key] else { return nil }
        guard let number = Double(text), number.isFinite, number >= 0 else { throw invalid("Invalid nonnegative number \(key)") }
        return number
    }
    func coordinate(lat: String, lon: String) throws -> GeoCoordinate? {
        if self[lat] == nil, self[lon] == nil { return nil }
        guard let latitude = self[lat].flatMap(Double.init), let longitude = self[lon].flatMap(Double.init) else { throw invalid("Invalid coordinate fields") }
        return try GeoCoordinate(latitude: latitude, longitude: longitude)
    }
}
