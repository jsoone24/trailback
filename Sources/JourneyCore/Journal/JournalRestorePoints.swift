import Foundation

/// Which earlier saved records of a day are offered for 원래대로 복원. Writing saves by itself every
/// moment, so the history is mostly saves seconds apart: the day's first record and the record the
/// current writing began from are always offered by name, and the saves between are thinned.
public enum JournalRestorePoints {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let createdAt: Date
        /// A save of the owner's writing; anything else (start, restore, new sources) is kept as a point.
        public let isEdit: Bool
        public init(id: UUID, createdAt: Date, isEdit: Bool) { self.id = id; self.createdAt = createdAt; self.isEdit = isEdit }
    }
    public enum Role: Equatable, Sendable { case first, beforeSession, saved }
    public struct Point: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let createdAt: Date
        public let role: Role
    }

    /// `history` is the day's records, oldest first. The result is newest first and never holds the
    /// current record. `spacing` is the least time between two thinned saves; a save that ends a spell
    /// of writing (nothing saved for `spacing` after it) is kept too. At most `limit` thinned saves.
    public static func select(history: [Entry], currentID: UUID, sessionStartID: UUID?,
                              spacing: TimeInterval = 600, limit: Int = 10) -> [Point] {
        let ordered = history.sorted { $0.createdAt < $1.createdAt }
        let firstID = ordered.first?.id
        var points: [Point] = []
        var saved = 0
        var lastKept = ordered.first { $0.id == currentID }?.createdAt ?? ordered.last?.createdAt ?? .distantFuture
        for (index, entry) in ordered.enumerated().reversed() where entry.id != currentID {
            if entry.id == firstID { points.append(.init(id: entry.id, createdAt: entry.createdAt, role: .first)); continue }
            if entry.id == sessionStartID {
                points.append(.init(id: entry.id, createdAt: entry.createdAt, role: .beforeSession)); lastKept = entry.createdAt; continue
            }
            let endsSpell = index + 1 < ordered.count && ordered[index + 1].createdAt.timeIntervalSince(entry.createdAt) >= spacing
            guard saved < limit, !entry.isEdit || endsSpell || lastKept.timeIntervalSince(entry.createdAt) >= spacing else { continue }
            points.append(.init(id: entry.id, createdAt: entry.createdAt, role: .saved)); saved += 1; lastKept = entry.createdAt
        }
        return points
    }

    /// A short time for the menu: 오늘 14:32, 어제 09:05, otherwise 11월 3일 14:32 (with the year when it differs).
    public static func timeText(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let clock = String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day
        if days == 0 { return String(localized: "오늘 \(String(describing: clock))") }
        if days == 1 { return String(localized: "어제 \(String(describing: clock))") }
        let day = String(localized: "\(String(time.month ?? 0))월 \(String(time.day ?? 0))일 \(String(describing: clock))")
        return time.year == calendar.component(.year, from: now) ? day : String(localized: "\(String(time.year ?? 0))년 \(String(describing: day))")
    }
}
