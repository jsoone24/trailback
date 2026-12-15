import Foundation

/// Membership in this exact analysis, not a prediction of the route after a correction.
public struct PhotoRouteUsage: Equatable, Sendable {
    public enum State: Sendable { case current, missingAnalysis, outdated }
    public enum Kind: Sendable { case movement, gap, visit }
    public enum Position: Sendable { case first, middle, last, only }
    public struct Interval: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let kind: Kind
        public let start, end: Date
        public let position: Position
        public let sharedWaypoint: Bool
    }
    public let state: State
    public let intervals: [Interval]

    public init(photoID: UUID, in workspace: TripWorkspace) {
        guard let analysis = workspace.analysis else { state = .missingAnalysis; intervals = []; return }
        guard !workspace.isHistorical, !workspace.isAnalysisStale, analysis.tripRevisionID == workspace.revision.id
        else { state = .outdated; intervals = []; return }
        state = .current
        let (direct, shared) = Self.linkedPointIDs(photoID, analysis: analysis, observations: workspace.observations)
        guard !direct.isEmpty else { intervals = []; return }
        func interval(_ id: UUID, _ kind: Kind, _ start: Date, _ end: Date, _ points: [UUID]) -> Interval? {
            guard let index = points.firstIndex(where: { direct.contains($0) || shared.contains($0) }) else { return nil }
            let position: Position = points.count == 1 ? .only : index == 0 ? .first : index == points.count - 1 ? .last : .middle
            return Interval(id: id, kind: kind, start: start, end: end, position: position, sharedWaypoint: !direct.contains(points[index]))
        }
        intervals = (analysis.movements.compactMap { interval($0.id, $0.kind == .movement ? .movement : .gap, $0.start, $0.end, $0.pointIDs) }
            + analysis.visits.compactMap { interval($0.id, .visit, $0.start, $0.end, $0.pointIDs) })
            .sorted { a, b in a.start != b.start ? a.start < b.start : a.end != b.end ? a.end < b.end : a.id.uuidString < b.id.uuidString }
    }

    static func linkedPointIDs(_ photoID: UUID, analysis: TripAnalysis, observations: [TrackObservation]) -> (Set<UUID>, Set<UUID>) {
        let direct = Set(observations.lazy.filter { $0.recallPhotoID == photoID }.map(\.id))
        guard !direct.isEmpty else { return ([], []) }
        var shared = Set<UUID>()
        for pair in analysis.reviewedShutterPairs ?? [] where pair.rawPhotoID == photoID && direct.contains(pair.rawPointID) {
            shared.insert(pair.referencePointID)
        }
        for group in analysis.coincidentPhotoWaypoints ?? [] {
            if let first = group.members.first, group.members.dropFirst().contains(where: {
                $0.photoID == photoID && direct.contains($0.pointID)
            }) { shared.insert(first.pointID) }
        }
        return (direct, shared)
    }
}
