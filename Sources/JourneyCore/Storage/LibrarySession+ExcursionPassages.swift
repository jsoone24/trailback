import Foundation

public struct ExcursionInterval: Identifiable, Sendable {
    public var id: String { "\(movementID):" + passage.id }
    public let movementID: UUID, passage: ExcursionPassage, start: Date, end: Date
    public let firstPoint: GeoCoordinate, lastPoint: GeoCoordinate
}

extension LibrarySession {
    /// Never reuse a prior comparison or bypass the digest check on a cached network.
    func excursionNetwork(source: NetworkDataset) throws -> RoadNetwork {
        let bytes = try rawNetwork(source: source), key = RetainedRoadNetworkKey(source)
        if let cached = excursionLineCache.value(for: key) { return cached }
        let graph = try network(source: source, verifiedBytes: bytes)
        return try excursionLineCache.extract(from: graph, key: key)
    }

    /// Search a retained local file once per requested day. No route, place, or visit is saved.
    public func dayExcursionPassages(workspace: TripWorkspace, day: TripRecallDay, movementID: UUID? = nil) throws -> [ExcursionInterval] {
        guard !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis else {
            throw LibraryError.temporal(String(localized: "여행의 현재 위치 기록으로 분석한 뒤 비교하세요."))
        }
        let indexed = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id,$0) })
        let groups = analysis.movements.compactMap { movement -> (UUID,[TrackObservation])? in
            guard (movementID == nil || movementID == movement.id), day.contains(movement.start), (2...64).contains(movement.pointIDs.count) else { return nil }
            let pts = movement.pointIDs.compactMap { indexed[$0] }.sorted { $0.timestamp < $1.timestamp }
            guard pts.count == movement.pointIDs.count, pts.allSatisfy({ $0.origin == .photoGPS || $0.origin.isTrackEvidence }),
                  pts.first?.timestamp == movement.start, pts.last?.timestamp == movement.end else { return nil }
            return (movement.id,pts)
        }
        var results: [ExcursionInterval] = [], verified = Set<UUID>()
        for source in try networkDatasets() where source.includesTransportWays == true {
            let extent = source.coverageExtentV1
            let local = groups.filter { _, points in
                guard let extent, extent.isUsable else { return true }
                return points.allSatisfy { extent.contains($0.coordinate, marginMeters: 50) }
            }
            guard !local.isEmpty else { continue }
            try Task.checkCancellation()
            let graph = try excursionNetwork(source: source), ways = graph.ways
            guard !ways.isEmpty else { continue }
            for (id,points) in local {
                try Task.checkCancellation()
                for way in ways {
                    guard let candidate = try ExcursionPassage.compare(way, graph: graph, source: source, points: points) else { continue }
                    try verifyRoutingTrackSupport(points.filter { $0.origin.isTrackEvidence }, verified: &verified)
                    results.append(.init(movementID: id, passage: candidate, start: points[0].timestamp, end: points.last!.timestamp,
                        firstPoint: points[0].coordinate, lastPoint: points.last!.coordinate))
                }
            }
        }
        return results.sorted { ($0.start, $0.passage.attachmentMeters.max() ?? 0, $0.id) < ($1.start, $1.passage.attachmentMeters.max() ?? 0, $1.id) }
    }
}
