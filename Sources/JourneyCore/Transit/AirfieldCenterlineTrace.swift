import Foundation

extension AirfieldReference {
    public enum TraceResult: Sendable {
        case match(lineID: Int64, coordinates: [GeoCoordinate])
        case noSharedLine, ambiguous, unusable
    }

    /// Copies part of one mapped taxi centerline in the user's chosen order.
    /// It never joins ways, follows a runway or makes a claim about operations.
    public func traceTaxiCenterline(from start: GeoCoordinate, to end: GeoCoordinate,
        visibleLineIDs: Set<Int64>) throws -> TraceResult {
        let tolerance = 15.0
        var match: (Line, TraceLocation, TraceLocation)?
        for line in lines where visibleLineIDs.contains(line.id) && line.kind != .runway {
            try Task.checkCancellation()
            let starts = traceLocations(near: start, on: line, tolerance: tolerance)
            let ends = traceLocations(near: end, on: line, tolerance: tolerance)
            guard let first = starts.first, let last = ends.first else { continue }
            guard match == nil, starts.count == 1, ends.count == 1 else { return .ambiguous }
            match = (line, first, last)
        }
        guard let (line, first, last) = match else { return .noSharedLine }
        let lower = min(first.position, last.position), upper = max(first.position, last.position)
        guard upper - lower > 1e-8 else { return .unusable }
        let forwards = first.position < last.position
        var geometry = [forwards ? first.coordinate : last.coordinate]
        for index in line.coordinates.indices where lower < Double(index) && Double(index) < upper {
            if geometry.last != line.coordinates[index] { geometry.append(line.coordinates[index]) }
        }
        let endPoint = forwards ? last.coordinate : first.coordinate
        if geometry.last != endPoint { geometry.append(endPoint) }
        guard (2...512).contains(geometry.count),
              zip(geometry, geometry.dropFirst()).reduce(0, { $0 + GeoMath.distance($1.0, $1.1) }) >= 2 else { return .unusable }
        return .match(lineID: line.id, coordinates: forwards ? geometry : Array(geometry.reversed()))
    }

    private struct TraceLocation {
        let position: Double
        let coordinate: GeoCoordinate
        let distance: Double
    }

    private func traceLocations(near anchor: GeoCoordinate, on line: Line, tolerance: Double) -> [TraceLocation] {
        let candidates = zip(line.coordinates, line.coordinates.dropFirst()).enumerated().compactMap { index, edge -> TraceLocation? in
            guard edge.0 != edge.1, let projected = GeoMath.project(anchor, onto: edge.0, to: edge.1),
                  projected.isUnique, projected.distanceMeters <= tolerance else { return nil }
            return .init(position: Double(index) + projected.fraction,
                coordinate: projected.coordinate, distance: projected.distanceMeters)
        }.sorted { ($0.distance, $0.position) < ($1.distance, $1.position) }
        guard let best = candidates.first else { return [] }
        // Two segments meeting at one vertex can give the same position.
        // A different equally close part of a folded line is not a safe pick.
        if let alternate = candidates.dropFirst().first(where: {
            $0.distance - best.distance <= 0.5 && abs($0.position - best.position) > 1e-7
        }) { return [best, alternate] }
        return [best]
    }
}
