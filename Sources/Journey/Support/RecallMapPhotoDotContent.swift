import Foundation
import JourneyCore
import MapKit
import SwiftUI

/// The day map's photos as small dots where the map stands them, under the group icons: one per photo,
/// or one per point of the screen where several photos stand.
///
/// Each dot is a `MapCircle`, whose radius is in metres, so a dot drawn the same size on screen needs
/// another radius at every zoom step, and MapKit makes every dot anew when its radius changes. The
/// radius is therefore taken from the zoom in steps of half a doubling (two of the projection's quarter
/// steps): the dots are remade at every other step, their radius staying between about 2 and 3 points.
/// Compared as a whole, so a redraw of the map that leaves the dots alone does not hand them to MapKit again.
struct RecallMapPhotoDotContent: MapContent, Equatable {
    struct Dot: Identifiable, Equatable {
        let id: UUID
        let latitude: Double
        let longitude: Double
        /// Metres: a dot about 5 points wide at the zoom shown.
        let radius: Double
        let dayNumber: Int
        /// Stands at an estimated position: drawn hollow.
        let estimated: Bool
    }
    let dots: [Dot]
    let satellite: Bool

    /// Dots on one map at most.
    static let limit = 600
    /// A dot's radius in points, at the middle of its zoom step.
    static let radiusPoints = 2.5

    init(dots: [Dot] = [], satellite: Bool = false) {
        self.dots = dots
        self.satellite = satellite
    }

    /// The dots of `groups`' photos inside `window`, none for the photos in `skipping` (an opened group
    /// draws those as icons). `dayNumber` names the day a photo's time falls on.
    init(_ groups: [RecallPhotoCluster], skipping skipped: Set<UUID>, window: RecallMapWindow, metresPerPoint: Double,
         satellite: Bool, dayNumber: (Date?) -> Int) {
        self.satellite = satellite
        guard let scale = Self.dotScale(metresPerPoint: metresPerPoint) else { dots = []; return }
        struct Spot: Hashable { let row: Int, column: Int }
        // Photos a point apart share a dot, on a grid held through the same steps as the radius. The
        // photos are taken in time order, not in their groups' order: the groups are laid out anew at
        // every zoom step, and a step that keeps the radius keeps which photo each dot stands for.
        let degrees = scale / 111_320, radius = Self.radiusPoints * scale
        var candidates: [(photo: TripPhotoMoment, coordinate: GeoCoordinate, estimated: Bool)] = []
        for group in groups {
            let estimated = group.id.hasPrefix(RecallMapClusterRequest.estimatedPrefix)
            for photo in group.photos where !skipped.contains(photo.id) {
                if let coordinate = photo.coordinate, window.contains(coordinate) { candidates.append((photo, coordinate, estimated)) }
            }
        }
        candidates.sort { a, b in
            a.photo.time == b.photo.time ? a.photo.id.uuidString < b.photo.id.uuidString
                : (a.photo.time ?? .distantFuture) < (b.photo.time ?? .distantFuture)
        }
        var seen = Set<Spot>(), made: [Dot] = []
        for (photo, coordinate, estimated) in candidates {
            guard seen.insert(Spot(row: Int(floor(coordinate.latitude / degrees)), column: Int(floor(coordinate.longitude / degrees)))).inserted else { continue }
            made.append(Dot(id: photo.id, latitude: coordinate.latitude, longitude: coordinate.longitude, radius: radius,
                dayNumber: dayNumber(photo.time), estimated: estimated))
            if made.count >= Self.limit { break }
        }
        dots = made
    }

    /// Ground metres per point the dots are sized for: the map's own scale, which moves in quarter
    /// doublings, taken in steps of half a doubling and centred on each step, so a dot drawn at
    /// `radiusPoints` of it is within a fifth of that size on screen.
    nonisolated static func dotScale(metresPerPoint: Double) -> Double? {
        guard metresPerPoint.isFinite, metresPerPoint > 0 else { return nil }
        // The quarter step the scale stands on, rounded so a scale on a boundary always pairs the same way.
        let quarters = (log2(metresPerPoint) * 4).rounded()
        let pair = (quarters / 2).rounded(.down)
        return pow(2, (pair * 2 + 0.5) / 4)
    }

    var body: some MapContent {
        ForEach(dots) { dot in
            let color = RecallMapStyle.color(day: dot.dayNumber, satellite: satellite)
            MapCircle(center: CLLocationCoordinate2D(latitude: dot.latitude, longitude: dot.longitude), radius: dot.radius)
                .foregroundStyle(dot.estimated ? Color.white : color)
                .stroke(dot.estimated ? color : Color.white, lineWidth: 1)
        }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.satellite == rhs.satellite && lhs.dots == rhs.dots
    }
}
