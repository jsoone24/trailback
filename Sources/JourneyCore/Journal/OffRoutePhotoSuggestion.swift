import Foundation

/// What the trip's other photos say about a photo taken somewhere the traveller could not have been
/// at that time: where the traveller was then, and when the traveller was near the place the photo
/// records. Either can be wrong in the photo (a friend's photo, a stale position, a camera clock), so
/// both are offered as suggestions; nothing is changed.
public struct OffRoutePhotoSuggestion: Equatable, Sendable {
    public struct Fix: Equatable, Sendable {
        public let time: Date
        public let coordinate: GeoCoordinate
        public init(time: Date, coordinate: GeoCoordinate) { self.time = time; self.coordinate = coordinate }
    }
    /// The trip's located photo closest in time: about where the traveller was when the photo was taken.
    public let place: Fix?
    /// The trip's photo taken closest to the recorded position, when one lies within `near` metres:
    /// about when the traveller was there.
    public let visit: Fix?

    public static func suggest(for photo: Fix, among others: [Fix], near: Double = 2_000) -> Self {
        let place = others.min { abs($0.time.timeIntervalSince(photo.time)) < abs($1.time.timeIntervalSince(photo.time)) }
        let visit = others.map { (fix: $0, meters: GeoMath.distance($0.coordinate, photo.coordinate)) }
            .filter { $0.meters <= near }.min { $0.meters < $1.meters }?.fix
        return .init(place: place, visit: visit)
    }

    /// The trip's photos that can say where the traveller was, by id: the positions the map draws. A
    /// recorded position the photos read together set aside (a rough guess, a repeated old reading, a
    /// jump no one could make) counts only at its estimate, or as recorded when the owner kept or
    /// confirmed it; otherwise a burst of rough guesses would vouch for one another.
    /// `recorded` are the photos' own embedded fixes, the ones read together; `located` every photo
    /// with a time and a position, embedded or not.
    public static func witnesses(recorded: [PhotoFixFusion.Fix], located: [(id: UUID, fix: Fix)],
        estimates: [UUID: GeoCoordinate], kept: Set<UUID>, excluded: Set<UUID>) -> [(id: UUID, fix: Fix)] {
        let aside = PhotoFixFusion.setAside(recorded)
        return located.compactMap { photo in
            guard !excluded.contains(photo.id) else { return nil }
            if let estimate = estimates[photo.id] { return estimate.isNullIsland ? nil : (photo.id, Fix(time: photo.fix.time, coordinate: estimate)) }
            guard !photo.fix.coordinate.isNullIsland, kept.contains(photo.id) || !aside.contains(photo.id) else { return nil }
            return photo
        }
    }
}

