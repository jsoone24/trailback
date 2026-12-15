import Foundation

/// Where a hop of the itinerary goes, by the place names of the two photo groups it joins.
public enum RecallHopPlaces {
    public static let unknown = String(localized: "장소 미확인")
    /// "강변 → 중앙역"; a hop inside one place reads "강변 안에서", and a group without a name
    /// reads 장소 미확인.
    public static func text(from: String?, to: String?) -> String {
        func clean(_ name: String?) -> String? {
            let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        let from = clean(from), to = clean(to)
        if let from, from == to { return String(localized: "\(String(describing: from)) 안에서") }
        return "\(from ?? unknown) → \(to ?? unknown)"
    }

    /// A flight's row when neither end has a name or an airport: it reads as the flight, not as two places
    /// nobody knows. A hop with a named end keeps its words.
    public static func flown(_ text: String) -> String {
        text == "\(unknown) → \(unknown)" ? String(localized: "비행") : text
    }
}
