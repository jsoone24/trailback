import Foundation

/// Whether a trip's map search may also ask Apple (area names never do): the consent the owner gave
/// before routes stopped being asked of Apple, read as it was stored (Settings' switch on and the trip
/// approved). Read only: nothing here sends anything, and nothing changes the stored choice.
enum AppleLookupConsent {
    /// Settings' former "Apple 길찾기 사용".
    static let enabledKey = "recall.appleDirections.enabled.v1"
    /// Each approved trip by id, with how it was approved ("appleFirst" or "appleOnly").
    static let sourcesKey = "recall.appleDirections.tripSources.v1"
    /// The approved trips of the earliest builds, before each trip had its own choice.
    static let legacyApprovedKey = "recall.appleDirections.trips.v1"

    /// Where builds before 1.0 kept a choice of OpenStreetMap for every trip, which approved none.
    static let localOnlyKeys = ["recall.directions.provider.v2", "recall.directions.provider"]

    /// As the earlier build's start-up read the stored choices: an owner who had picked OpenStreetMap
    /// for every trip approved none, and while the oldest list is kept, only the trips it lists are approved.
    static func allows(trip: UUID?, defaults: UserDefaults = .standard) -> Bool {
        guard let trip, defaults.bool(forKey: enabledKey),
              !localOnlyKeys.contains(where: { defaults.string(forKey: $0) == "openStreetMap" }) else { return false }
        let id = trip.uuidString
        if let legacy = defaults.stringArray(forKey: legacyApprovedKey) {
            guard legacy.contains(id) else { return false }
            return (defaults.dictionary(forKey: sourcesKey)?[id] as? String).map { ["appleFirst", "appleOnly"].contains($0) } ?? true
        }
        return (defaults.dictionary(forKey: sourcesKey)?[id] as? String).map { ["appleFirst", "appleOnly"].contains($0) } ?? false
    }
}
