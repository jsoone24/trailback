import Foundation

/// The order a started road lookup works through a trip. Every request of the whole trip is in it
/// once, whatever map is open: the days on screen come first, then the days after them, then the
/// days before, each in time order. Within the days on screen, the hops no stored route is drawn over
/// (`drawn`) come before those that already show a road, so the faint unknown links are filled first.
/// Switching days only reorders the work; it never drops it.
public enum RecallDirectionsQueue {
    /// Requests in working order. A hop inside a train ride drawn from the railway is left out.
    public static func ordered(_ requests: [RecallOnlineRoadPlan.Request], visible: [DateInterval],
        rail: [DateInterval] = [], drawn: [DateInterval] = []) -> [RecallOnlineRoadPlan.Request] {
        let available = requests.filter { request in
            !rail.contains { $0.start <= request.start.addingTimeInterval(60) && $0.end >= request.end.addingTimeInterval(-60) }
        }.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        guard let latest = visible.map(\.end).max() else { return available }
        var open: [RecallOnlineRoadPlan.Request] = [], covered: [RecallOnlineRoadPlan.Request] = []
        var after: [RecallOnlineRoadPlan.Request] = [], before: [RecallOnlineRoadPlan.Request] = []
        func overlaps(_ request: RecallOnlineRoadPlan.Request, _ interval: DateInterval) -> Bool {
            request.start < interval.end && request.end > interval.start
        }
        for request in available {
            if visible.contains(where: { overlaps(request, $0) }) {
                if drawn.contains(where: { overlaps(request, $0) }) { covered.append(request) } else { open.append(request) }
            } else if request.start >= latest { after.append(request) }
            else { before.append(request) }
        }
        return open + covered + after + before
    }

    /// What a request is tried as next when its mode found nothing to draw: a train the owner did not
    /// choose, with no railway joining its two ends, is looked up as a road (the directions then try
    /// a drive and a walk, and a hop neither fits stays an unknown link). Nil when the failure
    /// stands: the owner chose the mode, or nothing else is left to try.
    public static func fallbackMode(after mode: TravelMode, cause: RecallHopLookupFailure.Cause, chosen: Bool) -> TravelMode? {
        !chosen && mode == .rail && cause == .noRailway ? .road : nil
    }

    /// The legs a request is worked as with a mode: one per hop between its waypoints, or a single
    /// leg drawn on this Mac for a train ride, a flight, a ferry crossing or a 기타 move.
    public static func legIDs(_ request: RecallOnlineRoadPlan.Request, mode: TravelMode) -> [String] {
        if mode == .rail || mode == .flight || mode == .ferry || (mode == .unknown && request.isOther) { return ["\(request.id):\(mode.rawValue):local"] }
        return (0..<max(0, request.points.count - 1)).map { "\(request.id):\(mode.rawValue):\($0)" }
    }
}
