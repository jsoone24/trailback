import Foundation

public enum TransitMode: String, Codable, Sendable {
    case tram, metro, rail, bus, ferry, cableCar, gondola, funicular, trolleybus, monorail, unknown
    init(routeType: Int) {
        self = [0: .tram, 1: .metro, 2: .rail, 3: .bus, 4: .ferry, 5: .cableCar, 6: .gondola, 7: .funicular, 11: .trolleybus, 12: .monorail][routeType] ?? .unknown
    }
}
public enum TravelEvidenceState: String, Codable, Sendable { case observed, inferred, unknown }
public struct GTFSStop: Codable, Sendable {
    public let id: String
    public let name: String
    public let coordinate: GeoCoordinate?
    public let parentStation: String?
    public let locationType: Int
}
public struct GTFSRoute: Codable, Sendable {
    public let id: String
    public let name: String
    public let type: Int
    public var mode: TransitMode { TransitMode(routeType: type) }
}
public struct GTFSTrip: Codable, Sendable {
    public let id: String
    public let routeID: String
    public let serviceID: String
    public let shapeID: String?
    public let headsign: String
}
public struct GTFSCall: Codable, Sendable {
    public let tripID: String
    public let stopID: String
    public let sequence: Int
    public let arrival: Int?
    public let departure: Int?
    public let shapeDistance: Double?
    public let pickup: Int
    public let dropOff: Int
    public let approximate: Bool
}
public struct GTFSShapePoint: Codable, Sendable {
    public let sequence: Int
    public let coordinate: GeoCoordinate
    public let distance: Double?
}
public struct GTFSCalendar: Codable, Sendable {
    public let weekdays: Set<Int>
    public let firstDay: String
    public let lastDay: String
}
public struct GTFSScheduledLeg: Codable, Sendable {
    public let tripID: String
    public let routeID: String
    public let fromStopID: String
    public let toStopID: String
    public let fromSequence: Int
    public let toSequence: Int
    public let mode: TransitMode
    public let departure: Date
    public let arrival: Date
    public let geometry: [GeoCoordinate]?
    public let approximateTimes: Bool
    public let assumptions: [String]
    public let evidenceState: TravelEvidenceState
}
public struct GTFSFeed: Codable, Sendable {
    public let timeZoneID: String
    public let stops: [String: GTFSStop]
    public let routes: [String: GTFSRoute]
    public let trips: [String: GTFSTrip]
    public let calls: [String: [GTFSCall]]
    public let shapes: [String: [GTFSShapePoint]]
    public let calendars: [String: GTFSCalendar]
    public let exceptions: [String: [String: Bool]]
    public let excludedScheduleTrips: Set<String>
    public let warnings: [String]
    public let transfers: [GTFSTransfer]

    public var firstPublishedDay: String?
    public var lastPublishedDay: String?

    struct ShapePattern: Hashable {
        let shapeID: String
        let stopIDs: [String]
        let railTerminals: Bool
        let isFirstCall, isLastCall: Bool
    }

    public func scheduledLegs(from: String, to: String, day: GTFSServiceDay, limit: Int = 100,
        departureWindow: DateInterval? = nil, arrivalWindow: DateInterval? = nil) throws -> [GTFSScheduledLeg] {
        try scheduledLegs(from: from, to: to, day: day, limit: limit, departureWindow: departureWindow,
                          arrivalWindow: arrivalWindow, includeOrderedGeometry: true)
    }

    func scheduledLegs(from: String, to: String, day: GTFSServiceDay, limit: Int,
        departureWindow: DateInterval?, arrivalWindow: DateInterval?, includeOrderedGeometry: Bool, tripIDs: Set<String>? = nil) throws -> [GTFSScheduledLeg] {
        guard stops[from] != nil, stops[to] != nil, from != to, (1...1000).contains(limit) else { throw LibraryError.temporal(String(localized: "서로 다른 출발·도착 정류장을 고르고 검색 결과 한도를 1~1,000건으로 설정하세요.")) }
        var result: [GTFSScheduledLeg] = []
        var alignments: [ShapePattern: GTFSOrderedShape?] = [:]
        for window in [departureWindow, arrivalWindow].compactMap({ $0 }) {
            guard window.start.timeIntervalSince1970.isFinite, window.end.timeIntervalSince1970.isFinite,
                  window.duration <= 7 * 86400 else { throw LibraryError.temporal(String(localized: "시간표 검색 시각 범위를 확인하세요.")) }
        }
        let eligible = tripIDs.map { $0.compactMap { trips[$0] } } ?? Array(trips.values)
        for trip in eligible.sorted(by: { $0.id < $1.id }) where !excludedScheduleTrips.contains(trip.id) && isActive(trip.serviceID, day: day) {
            try Task.checkCancellation()
            let times = calls[trip.id] ?? []
            for board in times where board.stopID == from && board.pickup == 0 {
                for alight in times where alight.stopID == to && alight.sequence > board.sequence && alight.dropOff == 0 {
                    guard let start = board.departure, let end = alight.arrival, end >= start, let route = routes[trip.routeID] else { continue }
                    let departure = try GTFSServiceClock.instant(day: day, seconds: start, timeZoneID: timeZoneID)
                    let arrival = try GTFSServiceClock.instant(day: day, seconds: end, timeZoneID: timeZoneID)
                    guard departureWindow.map({ departure >= $0.start && departure <= $0.end }) ?? true,
                          arrivalWindow.map({ arrival >= $0.start && arrival <= $0.end }) ?? true else { continue }
                    let measured = slice(trip: trip, board: board, alight: alight)
                    let geometry = try measured ?? (includeOrderedGeometry
                        ? orderedSlice(trip: trip, times: times, board: board, alight: alight, cache: &alignments) : nil)
                    let geometryNote = geometry == nil ? "Stop-to-shape alignment is unavailable; segment geometry remains unknown."
                        : measured != nil ? "Geometry is clipped using the feed's shape_dist_traveled units; network accuracy and historical validity are not verified."
                        : "Geometry is clipped by aligning the published stop sequence to the published shape. This is a hypothesis, not a recorded track."
                    result.append(GTFSScheduledLeg(tripID: trip.id, routeID: route.id, fromStopID: from, toStopID: to, fromSequence: board.sequence, toSequence: alight.sequence,
                        mode: route.mode, departure: departure, arrival: arrival,
                        geometry: geometry, approximateTimes: board.approximate || alight.approximate,
                        assumptions: ["Published schedule candidate, not evidence of boarding or actual operation.", "Times use the agency timezone and declared service day; delays and cancellations are unknown.", geometryNote], evidenceState: .inferred))
                    guard result.count <= 10_000 else { throw LibraryError.temporal(String(localized: "대조할 운행 조합이 너무 많습니다. 시간표 자료 범위를 좁혀 다시 시도하세요.")) }
                }
            }
        }
        return Array(result.sorted { $0.departure == $1.departure ? $0.tripID < $1.tripID : $0.departure < $1.departure }.prefix(limit))
    }
    public func isActive(_ serviceID: String, day: GTFSServiceDay) -> Bool {
        if let firstPublishedDay, day.value < firstPublishedDay { return false }
        if let lastPublishedDay, day.value > lastPublishedDay { return false }
        if let override = exceptions[serviceID]?[day.value] { return override }
        guard let regular = calendars[serviceID] else { return false }
        return regular.firstDay <= day.value && day.value <= regular.lastDay && regular.weekdays.contains(day.weekday)
    }
    func orderedSlice(trip: GTFSTrip, times: [GTFSCall], board: GTFSCall, alight: GTFSCall,
                              cache: inout [ShapePattern: GTFSOrderedShape?]) throws -> [GeoCoordinate]? {
        guard let shapeID = trip.shapeID, let points = shapes[shapeID], times.count <= 500,
              times.allSatisfy({ $0.shapeDistance == nil }), points.allSatisfy({ $0.distance == nil }),
              let start = times.firstIndex(where: { $0.sequence == board.sequence }),
              let end = times.firstIndex(where: { $0.sequence == alight.sequence }) else { return nil }
        let rail = routes[trip.routeID].map { PhotoRailStations.accepts($0.mode) } ?? false
        func aligned(_ bounds: ClosedRange<Int>) throws -> GTFSOrderedShape? {
            let pattern = ShapePattern(shapeID: shapeID, stopIDs: times[bounds].map(\.stopID),
                railTerminals: rail, isFirstCall: bounds.lowerBound == 0, isLastCall: bounds.upperBound == times.count - 1)
            if let known = cache[pattern] { return known }
            let coordinates = pattern.stopIDs.compactMap { stops[$0]?.coordinate }
            let alignment = try coordinates.count == pattern.stopIDs.count ? GTFSOrderedShape(points: points, stops: coordinates,
                railTerminals: rail, isFirstCall: pattern.isFirstCall, isLastCall: pattern.isLastCall) : nil
            cache.updateValue(alignment, forKey: pattern)
            return alignment
        }
        if let complete = try aligned(0...(times.count - 1)) { return complete.slice(from: start, to: end) }
        // A remote station after alighting may be off the published line. Verify every
        // selected call against the ENTIRE shape, so a second possible passage still fails.
        guard rail, start < end, start != 0 || end != times.count - 1 else { return nil }
        let selected = Set(times[start...end].map(\.stopID))
        guard !times[..<start].contains(where: { selected.contains($0.stopID) }),
              !times[(end+1)...].contains(where: { selected.contains($0.stopID) }) else { return nil }
        return try aligned(start...end)?.slice(from: 0, to: end-start)
    }
    func slice(trip: GTFSTrip, board: GTFSCall, alight: GTFSCall) -> [GeoCoordinate]? {
        guard let shapeID = trip.shapeID, let points = shapes[shapeID], points.count >= 2,
              let start = board.shapeDistance, let end = alight.shapeDistance, start < end,
              points.allSatisfy({ $0.distance != nil }), let first = points.first?.distance, let last = points.last?.distance,
              start >= first, end <= last else { return nil }
        func coordinate(at distance: Double) -> GeoCoordinate? {
            for (a, b) in zip(points, points.dropFirst()) {
                guard let low = a.distance, let high = b.distance, low <= distance, distance <= high, high > low else { continue }
                return GeoMath.interpolate(a.coordinate, b.coordinate, fraction: (distance - low) / (high - low))
            }
            return nil
        }
        guard let a = coordinate(at: start), let b = coordinate(at: end) else { return nil }
        return [a] + points.filter { ($0.distance ?? 0) > start && ($0.distance ?? 0) < end }.map(\.coordinate) + [b]
    }
}
