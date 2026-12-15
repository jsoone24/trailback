import Foundation

extension GTFSFeed {
    /// Bounds are on the service day. A run after midnight on the last
    /// published day may still overlap the next civil day.
    func outsidePublishedRailPeriod(_ intervals: [DateInterval], latestClock: Int) throws -> String? {
        guard !intervals.isEmpty, firstPublishedDay != nil || lastPublishedDay != nil else { return nil }
        guard let zone = TimeZone(identifier: timeZoneID) else { throw LibraryError.temporal(String(localized: "시간표의 시간대를 확인하세요.")) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func civilDay(_ raw: String) throws -> (midnight: Date, end: Date, serviceDay: GTFSServiceDay) {
            let day = try GTFSServiceDay(raw)
            let noon = try GTFSServiceClock.instant(day: day, seconds: 43200, timeZoneID: timeZoneID)
            guard let interval = calendar.dateInterval(of: .day, for: noon) else { throw LibraryError.temporal(String(localized: "시간표 날짜를 확인하세요.")) }
            return (interval.start, interval.end, day)
        }
        let earliest = try firstPublishedDay.map { raw in
            let day = try civilDay(raw)
            return min(day.midnight, try GTFSServiceClock.instant(day: day.serviceDay, seconds: 0, timeZoneID: timeZoneID))
        }
        let latest = try lastPublishedDay.map { raw in
            let day = try civilDay(raw)
            return max(day.end, try GTFSServiceClock.instant(day: day.serviceDay, seconds: latestClock, timeZoneID: timeZoneID))
        }
        guard !intervals.contains(where: { span in
            (earliest.map { span.end > $0 } ?? true) && (latest.map { span.start < $0 } ?? true)
        }) else { return nil }
        func display(_ day: String) -> String { "\(day.prefix(4)).\(day.dropFirst(4).prefix(2)).\(day.suffix(2))" }
        let first = firstPublishedDay.map(display) ?? String(localized: "시작 미표기"), last = lastPublishedDay.map(display) ?? String(localized: "종료 미표기")
        return String(localized: "발행 기간: \(String(describing: first)) – \(String(describing: last))")
    }

    /// A timetable constrains the *portion* of the line, never the train's exact position.
    /// Intermediate stops with estimated/absent times are not timing anchors. Use the
    /// full published call sequence for geometry, including closed platforms and loops.
    func matchesScheduledPortions(_ points: [TrackObservation], leg: GTFSScheduledLeg) throws -> Bool {
        guard !points.isEmpty else { return true }
        guard let trip = trips[leg.tripID], let calls = calls[trip.id],
              let board = calls.first(where: { $0.sequence == leg.fromSequence }),
              let alight = calls.first(where: { $0.sequence == leg.toSequence }),
              let start = board.departure else { return false }
        let anchors = [board] + calls.filter { $0.sequence > board.sequence && $0.sequence < alight.sequence &&
            !$0.approximate && $0.arrival != nil && $0.departure != nil } + [alight]
        // The caller already tested the ordered full shape. Without an intermediate
        // exact clock, the whole leg is the narrowest published time window.
        guard anchors.count > 2 else { return true }
        let epoch = leg.departure.addingTimeInterval(-Double(start))
        let slack = 120.0, radius = 750.0
        let clocks = points.map { $0.timestamp.timeIntervalSince(epoch) }
        var supported = Set<Int>()
        var cache: [ShapePattern: GTFSOrderedShape?] = [:]
        for (a,b) in zip(anchors, anchors.dropFirst()) {
            try Task.checkCancellation()
            guard let dep = a.departure, let arr = b.arrival, arr >= dep else { return false }
            if a.sequence != board.sequence, let arrival = a.arrival, let station = stops[a.stopID]?.coordinate {
                for i in points.indices where clocks[i] >= Double(arrival) - slack && clocks[i] <= Double(dep) + slack &&
                    GeoMath.distance(points[i].coordinate, station) + (points[i].accuracyMeters ?? 0) <= radius {
                    supported.insert(i)
                }
            }
            let ids = points.indices.filter { !supported.contains($0) && clocks[$0] >= Double(dep) - slack && clocks[$0] <= Double(arr) + slack }
            guard !ids.isEmpty else { continue }
            guard let shape = try slice(trip: trip, board: a, alight: b) ?? orderedSlice(trip: trip, times: calls, board: a, alight: b, cache: &cache),
                  (2...100_000).contains(shape.count), let first = shape.first, let last = shape.last,
                  let from = stops[a.stopID]?.coordinate, let to = stops[b.stopID]?.coordinate,
                  GeoMath.distance(first, from) <= radius, GeoMath.distance(last, to) <= radius else { continue }
            let graph = RoadNetwork(nodes: Dictionary(uniqueKeysWithValues: shape.enumerated().map {
                (Int64($0.offset+1), NetworkNode(id: Int64($0.offset+1), coordinate: $0.element, tags: [:]))
            }), ways: [.init(id: 1, nodeIDs: shape.indices.map { Int64($0+1) }, tags: ["highway":"service"])], restrictions: [], warnings: [])
            let snaps = try NetworkSnapper.attach(ids.map { points[$0].coordinate }, to: graph, mode: .driving,
                maximumDistance: radius, candidatesPerPoint: 1)
            for (i, hit) in zip(ids, snaps.snaps) {
                if let best = hit.first, best.distanceMeters + (points[i].accuracyMeters ?? 0) <= radius { supported.insert(i) }
            }
        }
        return supported.count == points.count
    }
}
