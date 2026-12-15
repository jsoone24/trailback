import Foundation

/// The directed shape common to the compared direct services, never an observed ride.
public struct PhotoRailCorridor: Sendable {
    public struct Run: Sendable, Identifiable {
        public let id: String
        public let departure, arrival: Date
    }
    public let shape: [GeoCoordinate]
    public let runs: [Run]

    static func compare(_ candidates: [PhotoRailWindow.Candidate]) -> Self? {
        guard let first = candidates.first, first.onward == nil, let shape = first.leg.geometry,
              shape.count >= 2, shape.dropFirst().contains(where: { $0 != shape[0] }),
              candidates.allSatisfy({ $0.onward == nil && $0.leg.mode == first.leg.mode &&
                  $0.leg.fromStopID == first.leg.fromStopID && $0.leg.toStopID == first.leg.toStopID &&
                  $0.leg.geometry == shape }) else { return nil }
        return Self(shape: shape, runs: candidates.map { Run(id: $0.id, departure: $0.leg.departure, arrival: $0.leg.arrival) })
    }
}

extension PhotoRailDiscovery {
    /// Never pick one of two differing sources on the same movement for an automatic map overlay.
    public var commonDirectRoutes: [Match] {
        let groups = Dictionary(grouping: matches, by: { $0.id.movement })
        return matches.filter { match in
            guard let corridor = match.corridor, let group = groups[match.id.movement],
                  group.first?.id == match.id else { return false }
            return group.allSatisfy { $0.corridor?.shape == corridor.shape }
        }
    }
}
