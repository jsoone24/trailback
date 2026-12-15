import Foundation

enum FerryTerminalPairs {
    struct Pair: Sendable {
        let departure: TrackObservation
        let arrival: TrackObservation
        let wayIDs: Set<Int64>
        let stream: Int?
    }

    /// Only simple retained ferry components have unambiguous ends for this
    /// shortcut. A loop or a branched network still supports manual review.
    static func find(in source: RoadNetwork, observations: [TrackObservation], departureDay: TripRecallDay, streams: [[TrackObservation]] = []) throws -> [Pair] {
        let graph = TransportNetworkRouter.topology(in: source, mode: .ferry)
        var neighbours: [Int64: Set<Int64>] = [:]
        var waysAtNode: [Int64: Set<Int64>] = [:]
        for way in graph.ways {
            try Task.checkCancellation()
            for (a, b) in zip(way.nodeIDs, way.nodeIDs.dropFirst()) where a != b {
                neighbours[a, default: []].insert(b)
                neighbours[b, default: []].insert(a)
                waysAtNode[a, default: []].insert(way.id)
                waysAtNode[b, default: []].insert(way.id)
            }
        }
        let timelines = ([observations] + streams).map { points in
            let times = Dictionary(grouping: points, by: \.timestamp)
            return (times, times.keys.sorted())
        }
        var seen: Set<Int64> = [], pairs: [Pair] = [], checked = 0
        for start in neighbours.keys.sorted() where !seen.contains(start) {
            try Task.checkCancellation()
            var queue = [start], ends: [Int64] = [], wayIDs: Set<Int64> = [], branched = false
            seen.insert(start)
            while let node = queue.popLast() {
                try Task.checkCancellation()
                let adjacent = neighbours[node, default: []]
                if adjacent.count == 1 { ends.append(node) }
                if adjacent.count > 2 { branched = true }
                wayIDs.formUnion(waysAtNode[node, default: []])
                for next in adjacent where seen.insert(next).inserted { queue.append(next) }
            }
            guard !branched, ends.count == 2,
                  let a = graph.nodes[ends[0]]?.coordinate, let b = graph.nodes[ends[1]]?.coordinate,
                  GeoMath.distance(a, b) > 200 else { continue }
            checked += 1
            guard checked <= 64 else {
                throw LibraryError.temporal(String(localized: "이 자료의 페리 항로가 많습니다. 양쪽 위치 기록을 직접 고르세요."))
            }
            var seenPairs = Set<[UUID]>()
            for (index, (times, ordered)) in timelines.enumerated() {
                var previous: (side: Bool, point: TrackObservation)?
                for time in ordered {
                    try Task.checkCancellation()
                    let hits = times[time, default: []].compactMap { point -> (side: Bool, point: TrackObservation, distance: Double)? in
                        let da = GeoMath.distance(point.coordinate, a), db = GeoMath.distance(point.coordinate, b)
                        guard (da <= 100) != (db <= 100) else { return nil }
                        return (da <= 100, point, min(da, db))
                    }
                    guard let first = hits.min(by: { ($0.distance, $0.point.id.uuidString) < ($1.distance, $1.point.id.uuidString) }) else { continue }
                    guard hits.allSatisfy({ $0.side == first.side }) else { previous = nil; continue }
                    if let previous, previous.side != first.side, departureDay.contains(previous.point.timestamp),
                       time.timeIntervalSince(previous.point.timestamp) <= FerryAnchorDiscovery.maximumElapsedSeconds {
                        let ids = [previous.point.id, first.point.id]
                        if seenPairs.insert(ids).inserted {
                            pairs.append(.init(departure: previous.point, arrival: first.point, wayIDs: wayIDs,
                                stream: index == 0 ? nil : index - 1))
                        }
                        guard pairs.count <= 64 else {
                            throw LibraryError.temporal(String(localized: "확인할 출발·도착 조합이 많습니다. 양쪽 위치 기록을 직접 고르세요."))
                        }
                    }
                    previous = (first.side, first.point)
                }
            }
        }
        return pairs.sorted { ($0.departure.timestamp, $0.arrival.timestamp, $0.departure.id.uuidString, $0.arrival.id.uuidString) <
            ($1.departure.timestamp, $1.arrival.timestamp, $1.departure.id.uuidString, $1.arrival.id.uuidString) }
    }
}
