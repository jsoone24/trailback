import Foundation
import JourneyCore

/// Where 지도에서 위치 옮기기 frames the day map for a photo: where the app shows it (where the app moved it, or its
/// own place), else the located photos taken just before and after it in the trip, else the trip's
/// located photos. A photo with nothing known around it, or one the open trip does not hold, gets no
/// start at all, so the map never opens over the whole world or an unrelated continent. Photos the app
/// set aside as taken somewhere unreachable, and those taken out of the route, are no neighbours: the
/// map does not show them, and their fix is far away by definition.
enum PhotoPlaceEditStart {
    /// Two neighbours further apart than this (a flight between them) are not framed together; the one
    /// nearer in time is.
    static let neighbourSpanMeters = 100_000.0

    static func coordinates(for photoID: UUID, moments: [TripPhotoMoment], estimates: [UUID: GeoCoordinate],
                            excluded: Set<UUID> = []) -> [GeoCoordinate] {
        func usable(_ coordinate: GeoCoordinate?) -> GeoCoordinate? { coordinate.flatMap { $0.isNullIsland ? nil : $0 } }
        guard let index = moments.firstIndex(where: { $0.photoID == photoID }) else { return [] }
        let own = moments[index]
        // A set-aside photo's own fix is the one being doubted; the estimate made without it is not.
        if let coordinate = usable(estimates[photoID]) ?? (excluded.contains(photoID) ? nil : usable(own.coordinate)) { return [coordinate] }
        let located = moments.enumerated().compactMap { offset, moment -> (offset: Int, time: Date?, coordinate: GeoCoordinate)? in
            guard moment.photoID != photoID, !excluded.contains(moment.photoID),
                  let coordinate = usable(estimates[moment.photoID]) ?? usable(moment.coordinate) else { return nil }
            return (offset, moment.time, coordinate)
        }
        guard !located.isEmpty else { return [] }
        // Neighbours by capture time; a photo without one by its place in the trip's order. Each comes
        // with how far it is from the photo (seconds, or places in the order).
        typealias Neighbour = (gap: Double, coordinate: GeoCoordinate)
        var before: Neighbour?, after: Neighbour?
        if let time = own.time {
            for (_, other, coordinate) in located {
                guard let other else { continue }
                let gap = other.timeIntervalSince(time)
                if gap <= 0, -gap < (before?.gap ?? .infinity) { before = (-gap, coordinate) }
                if gap > 0, gap < (after?.gap ?? .infinity) { after = (gap, coordinate) }
            }
        } else {
            before = located.last { $0.offset < index }.map { (Double(index - $0.offset), $0.coordinate) }
            after = located.first { $0.offset > index }.map { (Double($0.offset - index), $0.coordinate) }
        }
        switch (before, after) {
        case let (before?, after?):
            if GeoMath.distance(before.coordinate, after.coordinate) <= neighbourSpanMeters { return [before.coordinate, after.coordinate] }
            return [before.gap <= after.gap ? before.coordinate : after.coordinate]
        case let (before?, nil): return [before.coordinate]
        case let (nil, after?): return [after.coordinate]
        case (nil, nil): return located.map(\.coordinate)
        }
    }
}
