import Foundation

/// Two intervals sharing the exact middle observation. This describes the records, not a traveled path.
public struct RouteCameraSequence: Identifiable, Sendable {
    public struct Capture: Identifiable, Sendable {
        public let id: UUID
        public let time: Date
        public let coordinate: GeoCoordinate
        public let model: String
    }
    public var id: UUID { incoming }
    public let incoming, outgoing: UUID
    public let first, middle, last: Capture
    public var captures: [Capture] { [first, middle, last] }
    public var outerDistance: Double { GeoMath.distance(first.coordinate, last.coordinate) }
    public var middleDistance: Double { min(GeoMath.distance(first.coordinate, middle.coordinate), GeoMath.distance(middle.coordinate, last.coordinate)) }

    /// The day, photos, and observations are from the currently displayed trip; no file or model access.
    public static func review(in workspace: TripWorkspace, day: TripRecallDay, movementID: UUID?,
                              metadata: (UUID) -> PhotoMetadata?) -> [Self] {
        guard !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis else { return [] }
        let moments = Dictionary(uniqueKeysWithValues: workspace.photos.map { ($0.id, $0) })
        let points = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        return find(analysis.movements, points: points, day: day, selected: movementID) { p in
            guard let id = p.recallPhotoID, let moment = moments[id], moment.time == p.timestamp,
                  moment.locationBasis == .embedded, moment.coordinate == p.coordinate, let info = metadata(id),
                  info.latitude == p.coordinate.latitude, info.longitude == p.coordinate.longitude,
                  let model = info.camera?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else { return nil }
            return .init(id: id, time: p.timestamp, coordinate: p.coordinate, model: model)
        }
    }

    static func find(_ movements: [MovementCandidate], points: [UUID: TrackObservation],
                     day: TripRecallDay, selected: UUID?, capture: (TrackObservation) -> Capture?) -> [Self] {
        let edges = movements.filter { $0.pointIDs.count == 2 && day.contains($0.start) && day.contains($0.end)
            && $0.start <= $0.end && $0.end.timeIntervalSince($0.start) <= 120 }
        let before = Dictionary(grouping: edges, by: { $0.pointIDs[1] })
        let after = Dictionary(grouping: edges, by: { $0.pointIDs[0] })
        var results: [Self] = []
        for (pivot, incoming) in before {
            guard incoming.count == 1, let outgoing = after[pivot], outgoing.count == 1,
                  let a = incoming.first, let b = outgoing.first, a.id != b.id,
                  selected == nil || selected == a.id || selected == b.id,
                  a.sourceID == b.sourceID, a.end == b.start, a.start < b.end,
                  b.end.timeIntervalSince(a.start) <= 120,
                  let x = points[a.pointIDs[0]], let y = points[pivot], let z = points[b.pointIDs[1]],
                  [x,y,z].allSatisfy({ $0.origin == .photoGPS && $0.sourceID == a.sourceID }),
                  x.timestamp == a.start, y.timestamp == a.end, z.timestamp == b.end,
                  let first = capture(x), let middle = capture(y), let last = capture(z),
                  Set([first.id, middle.id, last.id]).count == 3,
                  first.model.caseInsensitiveCompare(last.model) == .orderedSame,
                  first.model.caseInsensitiveCompare(middle.model) != .orderedSame else { continue }
            let item = Self(incoming: a.id, outgoing: b.id, first: first, middle: middle, last: last)
            if item.outerDistance <= 50 && item.middleDistance >= 150 { results.append(item) }
        }
        return results.sorted { ($0.first.time, $0.id.uuidString) < ($1.first.time, $1.id.uuidString) }
    }
}
