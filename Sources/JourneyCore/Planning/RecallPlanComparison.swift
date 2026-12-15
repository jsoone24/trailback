import Foundation

/// Temporal co-occurrence only. Neither a completed plan nor a confirmed visit is inferred.
public struct RecallPlanComparison: Sendable {
    public struct Row: Identifiable, Sendable {
        public var id: UUID { item.id }
        public let item: ItineraryItem
        public let isContinuation: Bool
        /// Half-open absolute interval, clipped to the selected civil day. Nil for untimed intent.
        public let timeWindow: DateInterval?
        public let photoCount: Int
        public let locationCount: Int
        /// Earliest six per kind. Counts cover the complete matching interval.
        public let photoIDs: [UUID]
        public let locationIDs: [UUID]
    }
    public let day: TripRecallDay
    public let planRevisionID: UUID?
    public let rows: [Row]
    public let dayPhotoCount: Int
    public let dayLocationCount: Int
    public let unknownTimePhotoCount: Int
    public let excludedDerivedLocationCount: Int

    public init(workspace: TripWorkspace, plan: ItineraryWorkspace, dayKey: String) throws {
        try Task.checkCancellation()
        guard !workspace.isHistorical else {
            throw ItineraryError.invalid(String(localized: "이전 분석과 최신 계획은 기준이 다릅니다. 최신 여행으로 돌아와 비교하세요."))
        }
        guard workspace.revision == plan.tripRevision,
              plan.revision.map({ $0.tripID == workspace.revision.trip.id }) ?? true else {
            throw ItineraryError.invalid(String(localized: "여행 자료와 계획의 기준이 달라졌습니다. 여행을 다시 열어 비교하세요."))
        }
        guard !plan.requiresCalendarReview else {
            throw ItineraryError.invalid(String(localized: "계획의 기간·시간대가 현재 여행과 다릅니다. ‘여행 계획’에서 날짜를 검토한 뒤 비교하세요."))
        }
        guard Set(workspace.photos.map(\.id)).count == workspace.photos.count,
              Set(workspace.observations.map(\.id)).count == workspace.observations.count else {
            throw ItineraryError.invalid(String(localized: "사진·위치 기록이 중복되어 비교할 수 없습니다. 여행 자료를 다시 읽으세요."))
        }
        let calendar = try ItineraryCalendar(workspace: plan)
        guard let day = calendar.days.first(where: { $0.id == dayKey }) else {
            throw ItineraryError.invalid(String(localized: "현재 여행의 일차를 선택하세요."))
        }
        self.day = day; planRevisionID = plan.revision?.id
        unknownTimePhotoCount = workspace.photos.filter { $0.time?.timeIntervalSince1970.isFinite != true }.count
        excludedDerivedLocationCount = workspace.observations.filter { $0.origin == .timelineDerived && day.contains($0.timestamp) }.count
        let photos = workspace.photos.compactMap { photo -> (id: UUID, time: Date)? in
            guard let time = photo.time, time.timeIntervalSince1970.isFinite, day.contains(time) else { return nil }
            return (photo.id, time)
        }.sorted(by: Self.ordered)
        let locations = workspace.observations.filter {
            $0.origin != .timelineDerived && $0.timestamp.timeIntervalSince1970.isFinite && day.contains($0.timestamp)
        }.map { (id: $0.id, time: $0.timestamp) }.sorted(by: Self.ordered)
        dayPhotoCount = photos.count; dayLocationCount = locations.count
        let primary = calendar.primaryItems(on: dayKey), continuing = calendar.continuingItems(on: dayKey)
        rows = try (primary + continuing).map { item in
            try Task.checkCancellation()
            let window: DateInterval?
            switch (item.draft.start, item.draft.end) {
            case (nil, nil): window = nil
            case let (.some(start), .some(end)):
                let ownDay = try CivilDay.interval(item.draft.day, zoneID: calendar.timeZoneID)
                guard start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite, start < end,
                      start >= ownDay.start, start < ownDay.end, start >= calendar.periodStart, end <= calendar.periodEnd,
                      max(start, day.interval.start) < min(end, day.interval.end) else {
                    throw ItineraryError.invalid(String(localized: "계획의 날짜·시간이 유효하지 않습니다. ‘여행 계획’에서 확인하세요."))
                }
                window = DateInterval(start: max(start, day.interval.start), end: min(end, day.interval.end))
            default: throw ItineraryError.invalid(String(localized: "시작이나 종료 시각이 빠진 계획입니다. ‘여행 계획’에서 확인하세요."))
            }
            let photoMatch = window.map { Self.matches(photos, interval: $0) } ?? (0, [])
            let locationMatch = window.map { Self.matches(locations, interval: $0) } ?? (0, [])
            return Row(item: item, isContinuation: item.draft.day != dayKey, timeWindow: window,
                photoCount: photoMatch.0, locationCount: locationMatch.0, photoIDs: photoMatch.1, locationIDs: locationMatch.1)
        }
    }

    private static func ordered(_ a: (id: UUID, time: Date), _ b: (id: UUID, time: Date)) -> Bool {
        a.time == b.time ? a.id.uuidString < b.id.uuidString : a.time < b.time
    }
    private static func matches(_ index: [(id: UUID, time: Date)], interval: DateInterval) -> (Int, [UUID]) {
        func lowerBound(_ time: Date) -> Int {
            var low = 0, high = index.count
            while low < high {
                let middle = (low + high) / 2
                if index[middle].time < time { low = middle + 1 } else { high = middle }
            }
            return low
        }
        let first = lowerBound(interval.start), last = lowerBound(interval.end)
        return (last - first, index[first..<min(last, first + 6)].map(\.id))
    }
}
