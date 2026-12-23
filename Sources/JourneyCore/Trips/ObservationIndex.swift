import Foundation

/// Earth-centered grid avoids longitude-wrap/pole special cases; final tests use geodesic distance.
public struct ObservationIndex: Sendable {
    private struct Cell: Hashable, Sendable { let x: Int; let y: Int; let z: Int }
    /// Each cell's points, and all of them, in time order: a question with a time window reads only the stretch of the window
    /// (a binary search for its start), not every point that was ever recorded there.
    private let cells: [Cell: [TrackObservation]]
    private let points: [TrackObservation]
    private let cellSize = 500.0
    public init(points: [TrackObservation]) {
        self.points = points.sorted { $0.timestamp < $1.timestamp }
        cells = Dictionary(grouping: self.points) { Self.cell($0.coordinate, cellSize: 500) }
    }
    public func near(_ coordinate: GeoCoordinate, radiusMeters: Double, during interval: DateInterval? = nil) -> [TrackObservation] {
        guard radiusMeters.isFinite, radiusMeters >= 0 else { return [] }
        let origin = Self.cell(coordinate, cellSize: cellSize)
        let span = min(100, Int(min(50_000, ceil(radiusMeters / cellSize))) + 1)
        // Each cell's points are tested where they lie: copying a cell's array into one list first cost more than the test.
        var found: [TrackObservation] = []
        func take(_ group: [TrackObservation]) {
            guard let range = interval else {
                for point in group where GeoMath.distance(coordinate, point.coordinate) <= radiusMeters { found.append(point) }
                return
            }
            // The first point at or after the window's start; the group is in time order, so the window is one stretch.
            var low = 0, high = group.count
            while low < high {
                let middle = (low + high) / 2
                if group[middle].timestamp < range.start { low = middle + 1 } else { high = middle }
            }
            var index = low
            while index < group.count, group[index].timestamp <= range.end {
                let point = group[index]
                if GeoMath.distance(coordinate, point.coordinate) <= radiusMeters { found.append(point) }
                index += 1
            }
        }
        if span > 12 { take(points) }
        else {
            for x in (origin.x - span)...(origin.x + span) {
                for y in (origin.y - span)...(origin.y + span) {
                    for z in (origin.z - span)...(origin.z + span) { if let group = cells[Cell(x: x, y: y, z: z)] { take(group) } }
                }
            }
        }
        return found
            .sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp }
    }
    private static func cell(_ coordinate: GeoCoordinate, cellSize: Double) -> Cell {
        let latitude = coordinate.latitude * .pi / 180, longitude = coordinate.longitude * .pi / 180
        let radius = 6_371_008.8
        return Cell(x: Int(floor(radius * cos(latitude) * cos(longitude) / cellSize)),
            y: Int(floor(radius * cos(latitude) * sin(longitude) / cellSize)), z: Int(floor(radius * sin(latitude) / cellSize)))
    }
}
