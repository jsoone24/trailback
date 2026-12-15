import Foundation

/// Earth-centered grid avoids longitude-wrap/pole special cases; final tests use geodesic distance.
public struct ObservationIndex: Sendable {
    private struct Cell: Hashable, Sendable { let x: Int; let y: Int; let z: Int }
    private let cells: [Cell: [TrackObservation]]
    private let points: [TrackObservation]
    private let cellSize = 500.0
    public init(points: [TrackObservation]) {
        self.points = points
        cells = Dictionary(grouping: points) { Self.cell($0.coordinate, cellSize: 500) }
    }
    public func near(_ coordinate: GeoCoordinate, radiusMeters: Double, during interval: DateInterval? = nil) -> [TrackObservation] {
        guard radiusMeters.isFinite, radiusMeters >= 0 else { return [] }
        let origin = Self.cell(coordinate, cellSize: cellSize)
        let span = min(100, Int(min(50_000, ceil(radiusMeters / cellSize))) + 1)
        var candidates: [TrackObservation] = []
        if span > 12 { candidates = points }
        else {
            for x in (origin.x - span)...(origin.x + span) {
                for y in (origin.y - span)...(origin.y + span) {
                    for z in (origin.z - span)...(origin.z + span) { candidates.append(contentsOf: cells[Cell(x: x, y: y, z: z)] ?? []) }
                }
            }
        }
        return candidates.filter { point in (interval.map { range in range.contains(point.timestamp) } ?? true) && GeoMath.distance(coordinate, point.coordinate) <= radiusMeters }
            .sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp }
    }
    private static func cell(_ coordinate: GeoCoordinate, cellSize: Double) -> Cell {
        let latitude = coordinate.latitude * .pi / 180, longitude = coordinate.longitude * .pi / 180
        let radius = 6_371_008.8
        return Cell(x: Int(floor(radius * cos(latitude) * cos(longitude) / cellSize)),
            y: Int(floor(radius * cos(latitude) * sin(longitude) / cellSize)), z: Int(floor(radius * sin(latitude) / cellSize)))
    }
}
