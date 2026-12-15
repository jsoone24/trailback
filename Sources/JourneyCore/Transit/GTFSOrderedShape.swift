import Foundation

/// Aligns a trip's published stop order to its own shape when the feed supplies no measures.
struct GTFSOrderedShape {
    private struct Position {
        let edge: Int
        let fraction: Double
        let meters: Double
        let coordinate: GeoCoordinate
        let offset: Double
    }

    private let points: [GTFSShapePoint]
    private let positions: [Position]

    init?(points: [GTFSShapePoint], stops: [GeoCoordinate], railTerminals: Bool = false, isFirstCall: Bool = true, isLastCall: Bool = true) throws {
        guard points.count >= 2, stops.count >= 2, points.count <= 20_000,
              stops.count <= 500, points.count * stops.count <= 500_000 else { return nil }
        let lengths = zip(points, points.dropFirst()).map { GeoMath.distance($0.coordinate, $1.coordinate) }
        guard lengths.allSatisfy(\.isFinite) else { return nil }
        var cumulative = [0.0]
        for length in lengths { cumulative.append(cumulative.last! + length) }
        var candidates: [[Position]] = []
        for (stopIndex, stop) in stops.enumerated() {
            try Task.checkCancellation()
            var projections: [Position] = []
            for i in lengths.indices where lengths[i] > 0.01 {
                guard let hit = GeoMath.project(stop, onto: points[i].coordinate, to: points[i + 1].coordinate) else { return nil }
                if !hit.isUnique && hit.distanceMeters <= 75 { return nil }
                let position = Position(edge: i, fraction: hit.fraction, meters: cumulative[i] + hit.fraction * lengths[i],
                    coordinate: hit.coordinate, offset: hit.distanceMeters)
                if let last = projections.last, abs(last.meters - position.meters) < 0.01 { continue }
                projections.append(position)
            }
            var visits: [Position] = []
            for i in projections.indices {
                let hit = projections[i]
                guard hit.offset <= 75,
                      i == 0 || hit.offset <= projections[i - 1].offset,
                      i == projections.count - 1 || hit.offset <= projections[i + 1].offset else { continue }
                // Tiny wiggles in the polyline are one passage, not another visit.
                if let previous = visits.last, hit.meters - previous.meters < 12 {
                    if hit.offset < previous.offset { visits[visits.count - 1] = hit }
                } else {
                    visits.append(hit)
                }
            }
            // A rail agency may locate a terminal at the station building, while the
            // published line ends on the platform. Only use the declared shape endpoint
            // when it is the unique nearby passage; never draw from it to the building.
            if visits.isEmpty, railTerminals, (isFirstCall && stopIndex == 0) || (isLastCall && stopIndex == stops.count - 1) {
                let arrival = stopIndex != 0
                let edge = arrival ? lengths.count - 1 : 0
                let endpoint = arrival ? points[points.count - 1].coordinate : points[0].coordinate
                let offset = GeoMath.distance(stop, endpoint), meters = arrival ? cumulative.last! : 0
                if let best = projections.map(\.offset).min(), offset <= 200, offset <= best + 5,
                   projections.allSatisfy({ $0.offset > best + 10 || abs($0.meters - meters) <= 100 }) {
                    visits = [Position(edge: edge, fraction: arrival ? 1 : 0, meters: meters, coordinate: endpoint, offset: offset)]
                }
            }
            guard !visits.isEmpty, visits.count <= 16 else { return nil }
            candidates.append(visits)
        }
        // The earliest and latest feasible alignments bound every ordered alignment.
        // Refuse a loop or repeated passage if the order cannot resolve it.
        var earliest: [Position] = []
        for visits in candidates {
            guard let position = visits.first(where: { $0.meters > (earliest.last?.meters ?? -2) + 1 }) else { return nil }
            earliest.append(position)
        }
        var latest = Double.infinity
        for (visits, first) in zip(candidates.reversed(), earliest.reversed()) {
            guard let position = visits.last(where: { $0.meters < latest - 1 }), position.meters == first.meters else { return nil }
            latest = position.meters
        }
        self.points = points
        positions = earliest
    }

    func slice(from: Int, to: Int) -> [GeoCoordinate]? {
        guard positions.indices.contains(from), positions.indices.contains(to), from < to else { return nil }
        let start = positions[from], end = positions[to]
        let firstInterior = start.edge + (start.fraction == 1 ? 2 : 1)
        let pastInterior = end.edge + (end.fraction == 0 ? 0 : 1)
        let interior = firstInterior < pastInterior ? points[firstInterior..<pastInterior].map(\.coordinate) : []
        return [start.coordinate] + interior + [end.coordinate]
    }
}
