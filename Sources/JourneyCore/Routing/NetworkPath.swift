import Foundation

public struct NetworkPath: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let mode: RoadMode
    public let waypointNodeIDs: [Int64]
    public let nodeIDs: [Int64]
    public let wayIDs: [Int64]
    public let geometry: [GeoCoordinate]
    public let distanceMeters: Double
    public let matchingCost: Double
    public let minimumDurationUnderProfile: TimeInterval
    public let minimumLegDurations: [TimeInterval]
    public let feasibleUnderProfile: Bool?
    public let method: String
    public let assumptions: [String]
    // Exact vertices where the driving search consumed each observation, including repeat visits.
    // Old candidates have no such evidence; do not guess their position on a loop.
    public internal(set) var matchedDrivingVertexIndices: [Int]? = nil

    // Keep the historical driving key readable; other modes now retain their own search offsets too.
    public internal(set) var matchedNonDrivingVertexIndices: [Int]? = nil
    /// On a vehicle's line that begins or ends with a walk (`AccessLegs`): the metres of each walk drawn
    /// at its start and end, part of `geometry` and `distanceMeters`. Nil on every other line and on
    /// lines saved before walks were drawn.
    public var accessWalk: AccessWalk? = nil

    public struct AccessWalk: Codable, Equatable, Sendable {
        /// A walk inside the line, between two rides: one journey's ride ends at a photo away from the road
        /// and the next one's walks on from it to a road again.
        public struct Inner: Codable, Equatable, Sendable {
            /// Metres from the start of the line to where the walk begins.
            public let alongMeters: Double
            public let meters: Double
            public init(alongMeters: Double, meters: Double) { self.alongMeters = alongMeters; self.meters = meters }
        }
        public let startMeters: Double
        public let endMeters: Double
        /// The walks between its rides, in order along the line; nil when there are none.
        public var inner: [Inner]? = nil
        public init(startMeters: Double, endMeters: Double, inner: [Inner]? = nil) {
            self.startMeters = startMeters; self.endMeters = endMeters
            self.inner = inner?.isEmpty == false ? inner : nil
        }
        /// The vehicle's own metres on a line of `total`.
        public func vehicleMeters(of total: Double) -> Double {
            max(0, total - startMeters - endMeters - (inner ?? []).reduce(0) { $0 + $1.meters })
        }
    }
    var matchedWaypointVertices: [Int]? {
        get { mode == .driving ? matchedDrivingVertexIndices : matchedNonDrivingVertexIndices }
        set {
            if mode == .driving { matchedDrivingVertexIndices = newValue }
            else { matchedNonDrivingVertexIndices = newValue }
        }
    }

    public var repeatedDirectedEdgeCount: Int {
        struct Edge: Hashable { let way: Int64; let from: Int64; let to: Int64 }
        var seen = Set<Edge>()
        return zip(wayIDs, zip(nodeIDs, nodeIDs.dropFirst())).count { way, nodes in
            !seen.insert(Edge(way: way, from: nodes.0, to: nodes.1)).inserted
        }
    }
}
