import Foundation

/// Which direction-specific fixed-time services the file describes. The range
/// is an envelope of published dates, not proof a trip ran on every one.
public enum TransitStopPairCalendar: Equatable, Sendable {
    case listed, noOrderedService, notListedOnDay
    case outsidePeriod(first: String, last: String)

    public var explanation: String {
        switch self {
        case .listed: String(localized: "이 방향의 편이 선택한 운행일에 시간표에 있습니다. 사진 시각·환승과 맞는지는 별도입니다.")
        case .noOrderedService: String(localized: "이 시간표에는 선택한 순서로 승하차할 수 있는 고정 시각의 직행편이 없습니다.")
        case .notListedOnDay: String(localized: "이 시간표에 같은 방향의 편은 있지만, 선택한 운행일에 적용되는 편은 없습니다.")
        case let .outsidePeriod(first, last): String(localized: "이 시간표에서 해당 방향의 편을 비교할 수 있는 날짜 범위는 \(String(describing: Self.date(first)))부터 \(String(describing: Self.date(last)))까지입니다. 여행 당시의 시간표가 필요합니다.")
        }
    }
    private static func date(_ s: String) -> String { "\(s.prefix(4)).\(s.dropFirst(4).prefix(2)).\(s.suffix(2))" }
}

extension GTFSFeed {
    public func calendar(from: String, to: String, day: GTFSServiceDay) throws -> TransitStopPairCalendar {
        guard stops[from] != nil, stops[to] != nil, from != to else { return .noOrderedService }
        var services = Set<String>()
        for trip in trips.values where !excludedScheduleTrips.contains(trip.id) && !services.contains(trip.serviceID) {
            try Task.checkCancellation()
            var boarded: Int?
            // Reader sorts calls by stop sequence. Match the same pickup, dropoff
            // and departure/arrival requirements as scheduledLegs.
            for call in calls[trip.id] ?? [] {
                if call.stopID == to, call.dropOff == 0, let arrival = call.arrival, let boarded, arrival >= boarded {
                    if isActive(trip.serviceID, day: day) { return .listed }
                    services.insert(trip.serviceID); break
                }
                if call.stopID == from, call.pickup == 0, let time = call.departure { boarded = min(boarded ?? time, time) }
            }
        }
        guard !services.isEmpty else { return .noOrderedService }
        var first: String?, last: String?
        func include(_ a: String, _ b: String) {
            let lo = max(a, firstPublishedDay ?? a), hi = min(b, lastPublishedDay ?? b)
            guard lo <= hi else { return }
            first = min(first ?? lo, lo); last = max(last ?? hi, hi)
        }
        for service in services {
            if let cal = calendars[service], !cal.weekdays.isEmpty { include(cal.firstDay, cal.lastDay) }
            for (added, active) in exceptions[service] ?? [:] where active { include(added, added) }
        }
        if let first, let last, day.value < first || day.value > last { return .outsidePeriod(first: first, last: last) }
        return .notListedOnDay
    }
}

extension LibrarySession {
    public func transitCalendarNotes(for proposal: TransitRouteProposal) throws -> [String] {
        guard let dataset = try transitDatasets().first(where: { $0.id == proposal.datasetID }),
              dataset.contentDigest == proposal.datasetDigest else { throw LibraryError.temporal(String(localized: "이 계산에 사용한 시간표를 다시 연결하세요.")) }
        let feed = try transitFeed(datasetID: dataset.id), day = try GTFSServiceDay(proposal.serviceDay)
        let stops = [proposal.fromStopID] + (proposal.viaStopID.map { [$0] } ?? []) + [proposal.toStopID]
        return try zip(stops, stops.dropFirst()).map { a, b in
            let calendar = try feed.calendar(from: a, to: b, day: day)
            return "\(feed.stops[a]?.name ?? a) → \(feed.stops[b]?.name ?? b): " + calendar.explanation
        }
    }
}
