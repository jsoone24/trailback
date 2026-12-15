import Foundation

/// The points the map's links pass through for a whole trip: the photos where their pins stand, with
/// those whose recorded reading was set aside left out, the owner's stops, and the recorded track
/// between them. Pure and free of any view state, so the map makes it away from the main actor.
public enum RecallTripPoints {
    /// One photo as the links see it: where its pin stands, and whether that stands against the
    /// impossible-trip check (`pinned`: the owner trusts or confirmed it) or is an estimate (`estimated`:
    /// a position the map placed, which a set-aside reading cannot take away).
    public struct Photo: Equatable, Sendable {
        public let id: UUID
        public let time: Date
        public let coordinate: GeoCoordinate
        public let pinned: Bool
        public let estimated: Bool
        /// The position is the camera's own GPS reading, not a pin or an estimate.
        public let observed: Bool
        public init(id: UUID, time: Date, coordinate: GeoCoordinate, pinned: Bool, estimated: Bool, observed: Bool = false) {
            self.id = id; self.time = time; self.coordinate = coordinate; self.pinned = pinned; self.estimated = estimated; self.observed = observed
        }
    }

    /// `fixes` are the photos' recorded readings, read together first: a linked camera's repeated old
    /// position is not a stop, nor is a position the device recorded as a rough guess
    /// (`PhotoFixFusion.setAside`). Raw records (`track`) shape the line between two photos only where
    /// they join both cleanly (`RecallConnectorBuilder.trackWaypoints`).
    public static func make(photos: [Photo], fixes: [PhotoFixFusion.Fix], stops: [RecallConnectorBuilder.Point],
                            track: [RecallConnectorBuilder.TrackSample]) -> [RecallConnectorBuilder.Point] {
        let (setAside, roughOnly) = PhotoFixFusion.asides(fixes)
        var photoPoints = photos.compactMap { photo -> RecallConnectorBuilder.Point? in
            guard photo.pinned || photo.estimated || !setAside.contains(photo.id) else { return nil }
            return .init(time: photo.time, coordinate: photo.coordinate, pinned: photo.pinned, observed: photo.observed)
        }
        photoPoints += standingRough(photos: photos, roughOnly: roughOnly, fixes: fixes, among: photoPoints + stops)
        return photoPoints + stops + RecallConnectorBuilder.trackWaypoints(photos: photoPoints + stops, track: track)
    }

    /// A rough reading the line passes through (`PhotoFixFusion.standsOnRoute`, the rule the analysis uses too).
    static func standingRough(photos: [Photo], roughOnly: Set<UUID>, fixes: [PhotoFixFusion.Fix],
                              among kept: [RecallConnectorBuilder.Point]) -> [RecallConnectorBuilder.Point] {
        guard !roughOnly.isEmpty, !kept.isEmpty else { return [] }
        let error = Dictionary(fixes.map { ($0.id, $0.accuracyMeters ?? 0) }, uniquingKeysWith: max)
        let ordered = kept.sorted { $0.time < $1.time }.map { (time: $0.time, coordinate: $0.coordinate) }
        return photos.compactMap { photo -> RecallConnectorBuilder.Point? in
            guard roughOnly.contains(photo.id), !photo.pinned, !photo.estimated, let meters = error[photo.id],
                  PhotoFixFusion.standsOnRoute(time: photo.time, coordinate: photo.coordinate, errorMeters: meters, among: ordered) else { return nil }
            return .init(time: photo.time, coordinate: photo.coordinate, pinned: false, observed: photo.observed)
        }
    }
}
