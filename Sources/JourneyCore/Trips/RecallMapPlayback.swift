import Foundation

public enum RecallMapPlayback {
    /// nil = no per-vertex timing; empty = insufficient checked vertices by this time.
    /// Never fabricates an interpolated position or animates an untimed network hypothesis.
    /// A long track is checked in runs side by side (`width`), each run by itself; only whether each
    /// run's first time is after the last time of the run before is left for afterwards, in order, so
    /// the line is the one the vertices read one after another give.
    public static func geometry(for layer: RecallMapLayer, asOf: Date, observations: [UUID: TrackObservation],
                                width: Int = RoutingTuning.workers, minimum: Int = 4_096) -> [GeoCoordinate]? {
        guard layer.kind == .sampleTrace else { return nil }
        guard asOf.timeIntervalSince1970.isFinite, layer.observationIDs.count == layer.geometry.count else { return [] }
        let count = layer.geometry.count
        let part = max(minimum, count / (max(1, width) * 4) + 1)
        guard width > 1, count > part else {
            return checked(layer, 0..<count, asOf: asOf, observations: observations).map { $0.eligible.count >= 2 ? $0.eligible : [] } ?? []
        }
        let runs = ParallelWork.mapInOrder(stride(from: 0, to: count, by: part).map { $0..<min($0 + part, count) }, width: width) {
            checked(layer, $0, asOf: asOf, observations: observations)
        }
        var eligible: [GeoCoordinate] = [], previous: Date?
        for run in runs {
            guard let run, previous.map({ run.first > $0 }) ?? true else { return [] }
            previous = run.last
            eligible += run.eligible
        }
        return eligible.count >= 2 ? eligible : []
    }

    /// The vertices of `range` read one after another: those taken by `asOf`, with the first and last
    /// times, or nil once one is missing, moved, made from the timeline or not after the one before.
    private static func checked(_ layer: RecallMapLayer, _ range: Range<Int>, asOf: Date, observations: [UUID: TrackObservation])
        -> (first: Date, last: Date, eligible: [GeoCoordinate])? {
        var eligible: [GeoCoordinate] = [], first: Date?, previous: Date?
        for index in range {
            let id = layer.observationIDs[index], coordinate = layer.geometry[index]
            guard let point = observations[id], point.coordinate == coordinate, point.origin != .timelineDerived,
                  point.timestamp.timeIntervalSince1970.isFinite, previous.map({ point.timestamp > $0 }) ?? true else { return nil }
            if first == nil { first = point.timestamp }
            previous = point.timestamp
            if point.timestamp <= asOf { eligible.append(coordinate) }
        }
        guard let first, let previous else { return (.distantPast, .distantPast, []) }
        return (first, previous, eligible)
    }
}
