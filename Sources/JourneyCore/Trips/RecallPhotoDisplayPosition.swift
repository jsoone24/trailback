import Foundation

/// Where a map stands a photo. A photo recorded on the wrong side of the way travelled (the other
/// carriageway, the far bank) is matched as lying on that way (`RoadSideCorrection`); the map stands
/// it there, on the line it draws, and keeps the recorded position to show beside it when the photo is
/// looked at. The move is an inference of the drawn road only: the stored observation, the photo's
/// own coordinates and everything the owner edits keep the recorded position.
public enum RecallPhotoDisplayPosition {
    /// A road the map draws for a move, by the means of travel it was matched for.
    public struct DrawnRoad: Equatable, Sendable {
        public let movementID: UUID
        public let mode: RoadMode
        public init(movementID: UUID, mode: RoadMode) { self.movementID = movementID; self.mode = mode }
    }

    /// The moves of the roads a map draws, by photo. `moves` is what the saved road matches moved, by
    /// move, means of travel and observation; only a road that is drawn counts, as the photo is stood
    /// on that line, and of two drawn roads that moved one photo the first. Only a position the photo
    /// itself recorded is moved: one the owner placed or reviewed stays where it was put, as does a
    /// record the owner chose to trust (`trusted`, by photo). A move of an observation in `unreachable`
    /// keeps that reason (`RoadPositionAdjustment.reason`): the map shows it as an inferred place.
    /// A move of an observation in `byTime` was put where its time falls on the route (its own reading is no
    /// reliable fix): it keeps that basis, and the map stands the photo there over any fused estimate.
    public static func adjustments(drawn: [DrawnRoad], moves: [UUID: [RoadMode: [UUID: GeoCoordinate]]],
        observations: [UUID: TrackObservation], trusted: Set<UUID> = [], unreachable: Set<UUID> = [],
        byTime: Set<UUID> = []) -> [UUID: RoadPositionAdjustment] {
        var result: [UUID: RoadPositionAdjustment] = [:]
        for road in drawn {
            guard let placed = moves[road.movementID]?[road.mode] else { continue }
            // In a fixed order, so two observations of one photo give the same answer every time.
            for (id, coordinate) in placed.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                guard let observation = observations[id], observation.origin == .photoGPS, let photo = observation.recallPhotoID,
                      !trusted.contains(photo), result[photo] == nil, observation.coordinate != coordinate else { continue }
                result[photo] = RoadPositionAdjustment(observationID: id, recorded: observation.coordinate, placed: coordinate,
                    basis: unreachable.contains(id) || byTime.contains(id) ? .timeInterpolated : nil, reason: unreachable.contains(id) ? .unreachable : nil)
            }
        }
        return result
    }

    /// Photos with a fused estimate that a drawn route put where their time falls (`adjustments`, `byTime`):
    /// the map stands them on the route instead of at the estimate, made from readings either side of a
    /// reading of their own that is no reliable fix. Never hidden: they keep a place either way.
    public static func placedOnRouteByTime(_ adjustments: [UUID: RoadPositionAdjustment], estimated: Set<UUID>) -> Set<UUID> {
        Set(adjustments.filter { estimated.contains($0.key) && $0.value.basis == .timeInterpolated }.keys)
    }

    /// The moves of the roads a map draws (`road`) with the stay-centre moves (`stay`), by photo; a
    /// photo's road move wins. A photo stood at its stay's centre that recorded exactly the position of a
    /// photo stood on a drawn road, within `twinSeconds` of it, is stood where that photo is: one
    /// recorded position is one place on the map, not the stay's centre and the road's start a line apart.
    public static func merged(road: [UUID: RoadPositionAdjustment], stay: [UUID: RoadPositionAdjustment],
        observations: [UUID: TrackObservation], twinSeconds: TimeInterval = 60) -> [UUID: RoadPositionAdjustment] {
        struct Key: Hashable { let latitude: Double, longitude: Double }
        var onRoad: [Key: [(time: Date, move: RoadPositionAdjustment)]] = [:]
        for move in road.values {
            guard let time = observations[move.observationID]?.timestamp else { continue }
            onRoad[Key(latitude: move.recorded.latitude, longitude: move.recorded.longitude), default: []].append((time, move))
        }
        var result = road
        for (photo, move) in stay where result[photo] == nil {
            let time = observations[move.observationID]?.timestamp
            let twin = time.flatMap { time in
                onRoad[Key(latitude: move.recorded.latitude, longitude: move.recorded.longitude)]?
                    .filter { abs($0.time.timeIntervalSince(time)) <= twinSeconds }
                    .min { (abs($0.time.timeIntervalSince(time)), $0.move.observationID.uuidString) < (abs($1.time.timeIntervalSince(time)), $1.move.observationID.uuidString) }
            }
            result[photo] = twin.map {
                RoadPositionAdjustment(observationID: move.observationID, recorded: move.recorded, placed: $0.move.placed, basis: $0.move.basis, reason: $0.move.reason)
            } ?? move
        }
        return result
    }

    /// The move that still holds for a photo: it has the position the move started from, recorded by
    /// the photo itself, and the owner has not chosen to keep that record. Nil for a photo placed by
    /// hand, one whose position changed since the road was matched, and one with no position.
    public static func current(_ adjustment: RoadPositionAdjustment?, for photo: TripPhotoMoment, trusted: Bool = false) -> RoadPositionAdjustment? {
        guard let adjustment, !trusted, photo.locationBasis == .embedded, photo.manualAnchor == nil,
              let recorded = photo.coordinate, !recorded.isNullIsland, recorded == adjustment.recorded,
              adjustment.placed != recorded else { return nil }
        return adjustment
    }

    /// Where a map stands the photo: on the drawn road when a move holds for it, else where it records.
    public static func coordinate(of photo: TripPhotoMoment, adjustment: RoadPositionAdjustment?, trusted: Bool = false) -> GeoCoordinate? {
        current(adjustment, for: photo, trusted: trusted)?.placed ?? photo.coordinate
    }
}
