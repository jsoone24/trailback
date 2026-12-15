import Foundation

/// 기타: a move travelled by something the app has no mode for (a cable car, a gondola, a funicular, a
/// horse, a rickshaw…), with the name the owner typed. No schema of its own: it is the move's review,
/// accepted with the mode left `.unknown`, the owner's name as its title and `reason` as its marker.
/// Only this marker makes an accepted `.unknown` review a 기타 one, so an older review accepted without
/// a mode (or a reviewed visit, which never has one) is never read as a name.
///
/// The map draws such a move as an inferred (dashed) straight connection between its two ends, never
/// looked up on roads; the itinerary and the text say its name.
public enum RecallOtherMode {
    /// The marker every 기타 review carries as its reason.
    public static let reason = "일정의 구간에서 직접 적은 기타 이동 수단"
    /// The longest name kept, in characters: a word or two, as a mode is.
    public static let maximumNameLength = 24
    /// The word said before the name where one is needed ("기타 · 케이블카"), and alone without one.
    public static let title = String(localized: "기타")
    /// The neutral symbol a 기타 move shows in place of a mode's.
    public static let symbol = "ellipsis.circle"

    /// The name as it is saved: trimmed, inner runs of white space made one space, cut to
    /// `maximumNameLength`. Nil for a name with nothing in it.
    public static func normalized(_ name: String) -> String? {
        let words = name.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        guard !words.isEmpty else { return nil }
        let joined = words.joined(separator: " ")
        return String(joined.prefix(maximumNameLength)).trimmingCharacters(in: .whitespaces)
    }

    /// Whether a review is a 기타 choice: accepted, mode `.unknown`, the marker as its reason and a name.
    public static func isOther(_ review: TripReviewRevision) -> Bool { name(of: review) != nil }
    /// The owner's name of a 기타 review; nil for any other review.
    public static func name(of review: TripReviewRevision) -> String? {
        guard review.decision == .accepted, review.mode == .unknown, review.reason == reason else { return nil }
        return normalized(review.title)
    }

    /// The mode the plans read off a move's latest review: the saved mode; `.unknown` for 기타 (the
    /// owner chose, and no road, railway or flight is looked for); nil when nothing was chosen.
    public static func acceptedMode(_ review: TripReviewRevision) -> TravelMode? {
        guard review.decision == .accepted else { return nil }
        if review.mode != .unknown { return review.mode }
        return isOther(review) ? .unknown : nil
    }

    /// The names the owner gave 기타 moves in this library, most recent first, each once (compared
    /// without regard to case), at most `limit`.
    public static func recentNames(_ reviews: [TripReviewRevision], limit: Int = 5) -> [String] {
        var seen = Set<String>(), names: [String] = []
        let ordered = reviews.sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString > $1.id.uuidString : $0.createdAt > $1.createdAt }
        for review in ordered {
            guard names.count < limit else { break }
            guard let name = name(of: review), seen.insert(name.lowercased()).inserted else { continue }
            names.append(name)
        }
        return names
    }

    /// How a 기타 move is said where its mode would be: its name, or "기타" without one.
    public static func text(_ name: String?) -> String { name ?? title }
    /// The help and accessibility words: "기타 · 케이블카".
    public static func spoken(_ name: String?) -> String { name.map { "\(title) · \($0)" } ?? title }
}
