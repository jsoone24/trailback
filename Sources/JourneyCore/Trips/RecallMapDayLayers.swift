import Foundation

/// Which stored routes a trip's map draws for its shown days, and on which day each is drawn (its
/// colour). The Mac app's maps (`RecallTripMapView.dayLayers`) and `trailbackd` read them alike.
public enum RecallMapDayLayers {
    /// The stored routes in `scope`, each on the day it falls in (`splitByDay`). Left out: everything
    /// but the recorded tracks while the analysis is stale, a hop the app reads as a flight (the links
    /// draw the whole flight), and an automatic road guess inside a train ride `rail` (the railway is the one line).
    public static func shown(_ layers: [RecallMapLayer], days: [TripRecallDay], rail: [DateInterval], stale: Bool,
                             scope: RecallMapDayScope) -> [RecallMapLayer] {
        let shown = layers.filter {
            (!stale || $0.kind == .sampleTrace) && !$0.isUnreviewedFlightHop &&
            !($0.kind == .unreviewedHypothesis && coveredByRail($0.start, $0.end, in: rail)) &&
            scope.overlaps(start:$0.start,end:$0.end)
        }
        return splitByDay(shown, days: days, scope: scope)
    }

    /// Whether a train ride runs over all of `start...end`, a minute either side aside.
    public static func coveredByRail(_ start: Date, _ end: Date, in rail: [DateInterval]) -> Bool {
        rail.contains { $0.start <= start.addingTimeInterval(60) && $0.end >= end.addingTimeInterval(-60) }
    }

    /// `transform` of every item, joined in the order of `items`, worked on side by side in runs of at
    /// least `minimum` items (fewer items stay on the calling thread). Only for pure work over the values handed in.
    public static func flatMapInRuns<Item, Result>(_ items: [Item], minimum: Int, width: Int = RoutingTuning.workers,
                                                   _ transform: (Item) -> [Result]) -> [Result] {
        let run = max(minimum, items.count / (max(1, width) * 4) + 1)
        guard items.count > run else { return items.flatMap(transform) }
        let starts = Array(stride(from: 0, to: items.count, by: run))
        return ParallelWork.mapInOrder(starts, width: width) { start in items[start..<min(start + run, items.count)].flatMap(transform) }
            .flatMap { $0 }
    }

    /// Each layer on the day it falls in, a recorded track cut into its days' parts. The layers read
    /// nothing of one another: worked on side by side in runs, joined in their order.
    public static func splitByDay(_ layers: [RecallMapLayer], days: [TripRecallDay], scope: RecallMapDayScope,
                                  width: Int = RoutingTuning.workers, minimum: Int = 32) -> [RecallMapLayer] {
        flatMapInRuns(layers, minimum: minimum, width: width) { layer -> [RecallMapLayer] in
            let key = days.first { $0.contains(layer.start) }?.id
            let last = days.first { $0.contains(max(layer.start, layer.end.addingTimeInterval(-0.001))) }?.id
            if key == last { return [layer.displaying(dayKey: key)] }
            // A recorded track is drawn day by day from its records' times; a route without them that
            // ends on a later day than it starts stays a several-day route (no day colour).
            guard layer.pointTimes != nil else { return [layer.displaying(dayKey: nil)] }
            return layer.dayParts(days).filter { scope.overlaps(start: $0.start, end: $0.end) }
        }
    }
}
