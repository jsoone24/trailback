import Foundation

/// Presentation chronology over corrected UTC timestamps. Recording clocks and
/// original metadata are never rewritten by geographic timezone selection.
public struct TripTravelChronology: Equatable, Sendable {
    public let days: [TripRecallDay]
    public let transitions: [TripTimeZoneTransition]
    public let warnings: [String]
    public let boundaryVersion: String

    private struct Anchor {
        let time: Date
        let coordinate: GeoCoordinate
        let zone: String
        let ids: [UUID]
        var inferred = false
    }

    /// A place the app or the owner put a moment of the trip at without a measured position: a photo the
    /// app placed from the photos around it, a photo the owner pinned, the airports of a ticket's flight.
    /// It says which zone the local time was in where nothing measured does.
    public struct InferredPlace: Hashable, Sendable {
        public let id: UUID
        public let time: Date
        public let coordinate: GeoCoordinate
        public init(id: UUID, time: Date, coordinate: GeoCoordinate) { self.id = id; self.time = time; self.coordinate = coordinate }
    }
    /// How far an inferred place may be off (the most the zone lookup takes): one this close to a border chooses no zone.
    static let inferredUncertaintyMeters = 1_000.0
    /// A measured position this close in time to an inferred place in another zone wins over it.
    static let measuredPrecedence: TimeInterval = 30 * 60

    public static func build(workspace: TripWorkspace, index: WorldTimeZoneIndex, width: Int = RoutingTuning.workers,
                             inferred: [InferredPlace] = []) throws -> Self {
        let trip = workspace.revision.trip
        _ = try TripRecallDay.days(for: trip) // existing interval/finite/bounded validation
        let points = workspace.observations.filter {
            $0.origin != .timelineDerived && ($0.accuracyMeters ?? 0) <= 200 &&
                $0.timestamp >= trip.start && $0.timestamp <= trip.end
        }.sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp }
        var anchors: [Anchor] = [], ambiguous = 0
        // Group equal instants first: contradictory simultaneous points cannot
        // choose a timezone by UUID order.
        var candidates: [Date: [(id: UUID, coordinate: GeoCoordinate, accuracy: Double)]] = Dictionary(grouping: points, by: \.timestamp)
            .mapValues { $0.map { ($0.id, $0.coordinate, max(25, $0.accuracyMeters ?? 25)) } }
        let observationTimes = Set(candidates.keys)
        // Linked photo evidence already holds every photo position the route uses; one it leaves out
        // (a received photo from somewhere the traveller was not, a rough guess) chooses no time zone.
        let photosLinked = workspace.observations.contains { $0.origin.isPhotoEvidence }
        for photo in workspace.photos where photo.locationBasis == .embedded && !photosLinked {
            guard let time = photo.time, let coordinate = photo.coordinate, !observationTimes.contains(time),
                  time >= trip.start, time <= trip.end else { continue }
            candidates[time, default: []].append((photo.id, coordinate, 25))
        }
        // Inferred places only where no measured position has the same instant.
        let measuredTimes = Set(candidates.keys)
        var inferredTimes = Set<Date>()
        for place in inferred where place.time >= trip.start && place.time <= trip.end && !measuredTimes.contains(place.time) {
            candidates[place.time, default: []].append((place.id, place.coordinate, inferredUncertaintyMeters))
            inferredTimes.insert(place.time)
        }
        func key(_ point: (id: UUID, coordinate: GeoCoordinate, accuracy: Double)) -> String {
            "\(point.coordinate.latitude.bitPattern):\(point.coordinate.longitude.bitPattern):\(point.accuracy.bitPattern)"
        }
        let times = candidates.keys.sorted()
        // Each distinct position is looked up once, side by side in runs; the index reads its file
        // and keeps its polygon edges under a lock. A failed lookup is thrown where the walk below
        // meets it, as when the lookups ran in turn.
        var distinct: [(key: String, coordinate: GeoCoordinate, accuracy: Double)] = [], seen = Set<String>()
        for time in times { for point in candidates[time] ?? [] where seen.insert(key(point)).inserted {
            distinct.append((key(point), point.coordinate, point.accuracy))
        } }
        let part = max(64, distinct.count / (max(1, width) * 4) + 1)
        let cancel = CancelFlag()
        let looked = try ParallelWork.orderedMap(Array(stride(from: 0, to: distinct.count, by: part)), width: width, cancel: cancel) { start in
            try distinct[start..<min(start + part, distinct.count)].map { place -> Result<[String], any Error> in
                if cancel.isSet { throw CancellationError() }
                return Result { try index.timeZoneIDs(at: place.coordinate, uncertaintyMeters: place.accuracy) }
            }
        }
        var cache: [String: Result<[String], any Error>] = [:]
        cache.reserveCapacity(distinct.count)
        for (place, found) in zip(distinct, looked.joined()) { cache[place.key] = found }
        for time in times {
            try Task.checkCancellation()
            guard let sameTime = candidates[time] else { continue }
            var zones = Set<String>(), unresolved = false
            for point in sameTime {
                guard let found = cache[key(point)] else { continue }
                let candidates = try found.get()
                if candidates.count != 1 { unresolved = true }
                zones.formUnion(candidates)
            }
            let guessed = inferredTimes.contains(time)
            // An inferred place by a border is no evidence, not a conflict worth a warning.
            guard !unresolved, zones.count == 1, let zone = zones.first, let first = sameTime.first else { if !guessed { ambiguous += 1 }; continue }
            anchors.append(.init(time: time, coordinate: first.coordinate, zone: zone, ids: sameTime.map(\.id), inferred: guessed))
        }
        anchors.sort { $0.time < $1.time }
        let measured = anchors.filter { !$0.inferred }
        anchors.removeAll { guess in
            guess.inferred && measured.contains { abs($0.time.timeIntervalSince(guess.time)) <= measuredPrecedence && $0.zone != guess.zone }
        }
        let first = anchors.first
        // The trip's own zone is often a guess from the nearest listed city, which can lie across a border.
        // When the first located evidence is in a zone that keeps the same clock then, the trip starts
        // there: nothing changed on the way, so no move between the two is reported.
        func sameClock(_ zone: String, as other: String, at time: Date) -> Bool {
            guard let one = TimeZone(identifier: zone), let two = TimeZone(identifier: other) else { return false }
            return one.secondsFromGMT(for: time) == two.secondsFromGMT(for: time)
        }
        let initialZone = first.map {
            $0.time.timeIntervalSince(trip.start) <= 6 * 3600 || sameClock($0.zone, as: trip.timeZoneID, at: $0.time) ? $0.zone : trip.timeZoneID
        } ?? trip.timeZoneID
        var currentZone = initialZone, transitions: [TripTimeZoneTransition] = []
        for anchor in anchors where anchor.zone != currentZone {
            transitions.append(.init(time: anchor.time, fromTimeZoneID: currentZone, toTimeZoneID: anchor.zone,
                observationIDs: anchor.ids, method: "offline-timezone-polygons:\(index.version):first-geographic-evidence"))
            currentZone = anchor.zone
        }
        var warnings: [String] = []
        if first.map({ $0.time.timeIntervalSince(trip.start) > 6 * 3600 }) ?? true {
            warnings.append(String(localized: "출발 직후의 위치 근거가 부족해 처음에는 여행에 지정한 시간대를 사용합니다."))
        }
        if ambiguous > 0 { warnings.append(String(localized: "시간대 경계·동시각 위치 충돌 \(String(describing: ambiguous))곳은 자동 전환 기준에서 제외했습니다.")) }
        if transitions.isEmpty, initialZone == trip.timeZoneID {
            return .init(days: try TripRecallDay.days(for: trip), transitions: [], warnings: warnings, boundaryVersion: index.version)
        }
        func calendar(_ id: String) throws -> Calendar {
            guard let zone = TimeZone(identifier: id) else { throw LibraryError.temporal(String(localized: "여행지 시간대를 확인할 수 없습니다.")) }
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone; return calendar
        }
        func civil(_ time: Date, _ zone: String) throws -> String {
            let components = try calendar(zone).dateComponents([.year, .month, .day], from: time)
            guard let y = components.year, let m = components.month, let d = components.day else { throw LibraryError.temporal(String(localized: "여행 날짜를 표시할 수 없습니다.")) }
            return String(format: "%04d-%02d-%02d", y, m, d)
        }
        // A fast, long-distance, source-bracketed journey may cross the old
        // timezone's midnight before arriving on the same local calendar date.
        // Keep this journey continuous; it is a chronology rule, not a flight ID.
        // One that arrives on a later local date is not: the arrival is that date's day.
        let travelWindows: [DateInterval] = try zip(anchors, anchors.dropFirst()).compactMap { before, after in
            let elapsed = after.time.timeIntervalSince(before.time)
            let distance = GeoMath.distance(before.coordinate, after.coordinate)
            guard before.zone != after.zone, elapsed > 0, elapsed <= 36 * 3600,
                  distance > 500_000, distance / elapsed > 70,
                  try civil(after.time, after.zone) == civil(before.time, before.zone) else { return nil }
            return DateInterval(start: before.time, end: after.time)
        }
        // A camera may still report the departure region just after its midnight.
        // A brief date change in that clock need not start a second journal day
        // if the destination independently settles back onto the current date.
        // This is a display rule only: it supplies no flight or corrected clock.
        var settledArrivals = Set<Date>()
        for i in anchors.indices.dropFirst() where anchors[i - 1].zone != anchors[i].zone {
            let arrival = anchors[i]
            guard GeoMath.distance(anchors[i - 1].coordinate, arrival.coordinate) > 500_000 else { continue }
            for next in anchors[(i + 1)...] {
                let elapsed = next.time.timeIntervalSince(arrival.time)
                guard next.zone == arrival.zone, elapsed <= 3600 else { break }
                if elapsed >= 300 { settledArrivals.insert(arrival.time); break }
            }
        }
        currentZone = initialZone
        var cursor = try calendar(currentZone).startOfDay(for: trip.start)
        var dayStart = cursor, dayZone = currentZone, dayLabel = try civil(trip.start, currentZone)
        var transitionIndex = 0, dayTransitions: [TripTimeZoneTransition] = [], days: [TripRecallDay] = []
        func appendDay(until end: Date) throws {
            guard end > dayStart, days.count < 3660 else { throw LibraryError.temporal(String(localized: "여행 일차 범위를 확인하세요.")) }
            days.append(.init(id: "travel:\(Int(dayStart.timeIntervalSince1970))", number: days.count + 1,
                interval: DateInterval(start: dayStart, end: end), localTimeZoneID: dayZone, civilDay: dayLabel, transitions: dayTransitions))
        }
        var iterations = 0
        while cursor <= trip.end {
            try Task.checkCancellation(); iterations += 1
            guard iterations <= 20_000 else { throw LibraryError.temporal(String(localized: "시간대 전환이 너무 많습니다. 위치·촬영 시간을 보정하세요.")) }
            guard let midnight = try calendar(currentZone).dateInterval(of: .day, for: cursor)?.end, midnight > cursor else {
                throw LibraryError.temporal(String(localized: "여행지 자정을 계산할 수 없습니다."))
            }
            let transition = transitionIndex < transitions.count ? transitions[transitionIndex] : nil
            if let transition, transition.time <= midnight {
                if transition.time > trip.end { break }
                dayTransitions.append(transition); currentZone = transition.toTimeZoneID
                cursor = max(cursor, transition.time); transitionIndex += 1
                continue
            }
            if let window = travelWindows.first(where: { $0.start < midnight && $0.end >= midnight }) {
                // Process the timezone transition at the arrival anchor before
                // selecting the next local midnight. Never reorder source times.
                cursor = window.end
                continue
            }
            if let transition, transition.time.timeIntervalSince(midnight) <= 3600,
               settledArrivals.contains(transition.time),
               try civil(transition.time, transition.toTimeZoneID) == dayLabel,
               try civil(transition.time, currentZone) != dayLabel {
                // Consume the transition now; all pre-transition photos retain
                // their departure-zone civil times, including the partial hour.
                dayTransitions.append(transition); currentZone = transition.toTimeZoneID
                cursor = transition.time; transitionIndex += 1
                continue
            }
            // The first fix after this midnight is already in the next zone, and it is still the day shown
            // there: the old zone's midnight passed while travelling, so it starts no day. Any fix in the
            // old zone after its midnight keeps that midnight.
            if let transition, try civil(transition.time, transition.toTimeZoneID) == dayLabel,
               !anchors.contains(where: { $0.time > midnight && $0.time < transition.time }) {
                if transition.time > trip.end { break }
                dayTransitions.append(transition); currentZone = transition.toTimeZoneID
                cursor = transition.time; transitionIndex += 1
                continue
            }
            // A day is the traveller's local date where they were. Flying west can bring a date already
            // shown back again; its midnight does not start a second day with the same or an earlier date.
            if try civil(midnight, currentZone) <= dayLabel {
                cursor = midnight
                continue
            }
            try appendDay(until: midnight)
            dayStart = midnight; cursor = midnight; dayZone = currentZone
            dayLabel = try civil(midnight, currentZone); dayTransitions = []
        }
        if days.isEmpty || dayStart <= trip.end {
            guard let end = try calendar(currentZone).dateInterval(of: .day, for: max(dayStart, trip.end))?.end else {
                throw LibraryError.temporal(String(localized: "마지막 여행 날짜를 계산할 수 없습니다."))
            }
            try appendDay(until: end)
        }
        return .init(days: days, transitions: transitions, warnings: warnings, boundaryVersion: index.version)
    }
}
