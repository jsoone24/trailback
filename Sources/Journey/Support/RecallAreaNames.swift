import Foundation
import JourneyCore
import Observation

/// Area names for photo groups and days, from the names the OpenStreetMap place data (the place store
/// on this Mac, else the hosted place pack) gave the library's spots at 다시 계산 (`nameOfflinePlaces`),
/// read from the library. Nothing is asked of any other service: a spot the place data has not named
/// has no area name. A name describes where the photos were taken; it never claims a visit to a venue.
@MainActor @Observable
final class RecallAreaNames {
    /// The kept names, by ~100 m spot (`key`).
    var offline: [String: OfflinePlaceNameSet.Entry] = [:]

    init() {}

    /// About 100 m: photos of one place share a name.
    static func key(_ coordinate: GeoCoordinate) -> String { OfflinePlaceNameSet.key(coordinate) }

    /// The spot's name in the app's language (`OfflinePlaceNameSet.areaName`).
    func name(at coordinate: GeoCoordinate?) -> String? {
        coordinate.flatMap { OfflinePlaceNameSet.areaName(offline[Self.key($0)]) }
    }
    /// The spot's own (local) name, read after `name(at:)` where the two differ (`OfflinePlaceNameSet.areaOriginal`).
    func original(at coordinate: GeoCoordinate?) -> String? {
        coordinate.flatMap { OfflinePlaceNameSet.areaOriginal(offline[Self.key($0)]) }
    }
    /// The city or town around a spot, for a day's title: the kept (Korean-first) name, which days are
    /// counted by (`dayTown`).
    func settlement(at coordinate: GeoCoordinate?) -> String? {
        coordinate.flatMap { offline[Self.key($0)]?.settlement }
    }
    /// The town a day is named by (`OfflinePlaceNameSet.dayName`), in the app's language as the day's own
    /// spots in it keep it (`Entry.shownSettlement`), so that another town kept by the same name elsewhere
    /// never lends it its names; else the kept name itself. Nil when no town holds enough of the day.
    func dayTown(_ located: [(time: Date, coordinate: GeoCoordinate)]) -> String? {
        let entries = located.map { (time: $0.time, entry: offline[Self.key($0.coordinate)]) }
        guard let town = OfflinePlaceNameSet.dayName(entries.map { ($0.time, $0.entry?.settlement) }) else { return nil }
        return entries.lazy.compactMap(\.entry).first { $0.settlement == town && $0.settlementNames != nil }?.shownSettlement ?? town
    }
}
