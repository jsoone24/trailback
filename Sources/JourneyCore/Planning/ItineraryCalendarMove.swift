import Foundation

/// A reviewable, immutable calendar proposal. Building it never writes any records.
public struct ItineraryCalendarMove: Identifiable, Sendable {
    public struct Entry: Identifiable, Sendable {
        public var id: UUID { before.id }
        public let before: ItineraryItem
        public let after: ItineraryItemDraft?
        public let issue: String?
    }
    public var id: UUID { source.id }
    public let source: ItineraryRevision
    public let destination: TripRevision
    public let entries: [Entry]
    public var canApply: Bool { entries.allSatisfy { $0.after != nil && $0.issue == nil } }

    public init(workspace: ItineraryWorkspace) throws {
        guard let saved = workspace.revision, saved.tripRevisionID != workspace.tripRevision.id else {
            throw ItineraryError.invalid(String(localized: "여행 정보가 바뀐 계획에서 날짜 이동을 열어주세요."))
        }
        let old = try ItineraryCalendar(workspace: workspace)
        let target = workspace.tripRevision.trip, days = try TripRecallDay.days(for: target)
        let indices = Dictionary(uniqueKeysWithValues: old.days.enumerated().map { ($0.element.id, $0.offset) })
        guard let sourceZone = TimeZone(identifier: saved.timeZoneID), let targetZone = TimeZone(identifier: target.timeZoneID) else {
            throw ItineraryError.invalid(String(localized: "저장한 계획과 현재 여행의 시간대를 확인하세요."))
        }
        var sourceCalendar = Calendar(identifier: .gregorian); sourceCalendar.timeZone = sourceZone
        var targetCalendar = Calendar(identifier: .gregorian); targetCalendar.timeZone = targetZone
        let formatter = ZoneFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = sourceCalendar; formatter.timeZone = sourceZone; formatter.dateFormat = "yyyy-MM-dd"
        source = saved; destination = workspace.tripRevision
        entries = saved.items.map { item in
            do {
                guard let index = indices[item.draft.day], days.indices.contains(index) else {
                    throw ItineraryError.invalid(String(localized: "새 여행에 이 일정의 일차가 없습니다. 여행 기간을 늘린 뒤 다시 확인하세요."))
                }
                let targetDay = days[index]
                var draft = item.draft; draft.day = targetDay.id
                switch (draft.start, draft.end) {
                case (nil, nil): break
                case let (.some(start), .some(end)):
                    guard start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite,
                          start < end, old.days[index].contains(start) else {
                        throw ItineraryError.invalid(String(localized: "저장한 일정의 시작·종료를 먼저 확인하세요."))
                    }
                    let sourceEndKey = formatter.string(from: end)
                    let utc = Calendar(identifier: .gregorian)
                    let from = try CivilDay.interval(item.draft.day, zoneID: "UTC").start
                    let to = try CivilDay.interval(sourceEndKey, zoneID: "UTC").start
                    var utcCalendar = utc; utcCalendar.timeZone = .gmt
                    guard let offset = utcCalendar.dateComponents([.day], from: from, to: to).day, (0...3660).contains(offset),
                          let shifted = utcCalendar.date(byAdding: .day, value: offset, to: try CivilDay.interval(targetDay.id, zoneID: "UTC").start) else {
                        throw ItineraryError.invalid(String(localized: "종료 날짜를 새 여행에 옮길 수 없습니다. 일정 시간을 먼저 확인하세요."))
                    }
                    let endKeyFormatter = ZoneFormatter(); endKeyFormatter.locale = Locale(identifier: "en_US_POSIX")
                    endKeyFormatter.calendar = utcCalendar; endKeyFormatter.timeZone = .gmt; endKeyFormatter.dateFormat = "yyyy-MM-dd"
                    let targetEndKey = endKeyFormatter.string(from: shifted)
                    draft.start = try Self.moveClock(start, sourceKey: item.draft.day, targetKey: targetDay.id,
                        sourceCalendar: sourceCalendar, targetCalendar: targetCalendar)
                    draft.end = try Self.moveClock(end, sourceKey: sourceEndKey, targetKey: targetEndKey,
                        sourceCalendar: sourceCalendar, targetCalendar: targetCalendar)
                    guard let newStart = draft.start, let newEnd = draft.end, newStart < newEnd,
                          newStart >= target.start, newEnd <= target.end else {
                        throw ItineraryError.invalid(String(localized: "옮긴 시간이 새 여행의 시작·종료 범위를 벗어납니다. 여행 기간이나 일정 시간을 확인하세요."))
                    }
                default: throw ItineraryError.invalid(String(localized: "저장한 일정의 시작·종료를 모두 확인하세요."))
                }
                return Entry(before: item, after: draft, issue: nil)
            } catch { return Entry(before: item, after: nil, issue: error.localizedDescription) }
        }
    }

    private static func moveClock(_ date: Date, sourceKey: String, targetKey: String,
        sourceCalendar: Calendar, targetCalendar: Calendar) throws -> Date {
        if sourceKey == targetKey, sourceCalendar.timeZone == targetCalendar.timeZone { return date }
        let day = try CivilDay.interval(targetKey, zoneID: targetCalendar.timeZone.identifier)
        // Do not match nanoseconds: repeated-time policy must compare the two whole-second occurrences.
        let components = sourceCalendar.dateComponents([.hour, .minute, .second], from: date)
        let before = day.start.addingTimeInterval(-1)
        guard let first = targetCalendar.nextDate(after: before, matching: components, matchingPolicy: .strict, repeatedTimePolicy: .first),
              first >= day.start, first < day.end else {
            throw ItineraryError.invalid(String(localized: "새 날짜에 존재하지 않는 현지 시각입니다. 서머타임 전환일의 시간을 먼저 수정하세요."))
        }
        guard let last = targetCalendar.nextDate(after: before, matching: components, matchingPolicy: .strict, repeatedTimePolicy: .last), first == last else {
            throw ItineraryError.invalid(String(localized: "새 날짜에 두 번 존재하는 현지 시각입니다. 서머타임 전환일의 시간을 먼저 수정하세요."))
        }
        let seconds = date.timeIntervalSince1970
        return first.addingTimeInterval(seconds - floor(seconds))
    }
}
