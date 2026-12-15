import Foundation

/// Source-only preparation for an optional online display provider. No provider
/// geometry is Codable or stored in the archive by this interface.
public struct RecallOnlineRoadPlan: Sendable {
    public struct Request: Identifiable, Sendable {
        public let id: String
        public let movementID: UUID
        public let stageID: UUID?
        public let mode: TravelMode
        public let points: [RecallRouteWaypoint]
        public let exclusions: [RouteExclusionArea]
        public let humanSelectedMode: Bool
        public let start: Date
        public let end: Date
    }
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let analysisID: UUID
    public let fingerprint: String
    public let requests: [Request]
    public let warnings: [String]
    /// A move of the analysis the plan has no request for and that nothing else draws (no recorded
    /// track, flight arc or taxi run): why it was left out, and where it starts and ends. The maps
    /// and the itinerary show a "?" on it. With `acceptsMode` the owner may say how it was travelled
    /// and a saved mode then puts it in the plan (see `forcedRequest`); without, the "?" only says why.
    public struct Unrouted: Equatable, Sendable {
        public let movementID: UUID
        public let start: Date, end: Date
        public let from: GeoCoordinate, to: GeoCoordinate
        public let reason: RecallUnknownHopReason
        public let acceptsMode: Bool
    }
    public var unrouted: [Unrouted] = []
    /// Moves the map draws as a flight, or as the aircraft taxiing beside one; the plan makes no request
    /// for them, and the itinerary names them by the line the map draws.
    public var flying: Set<UUID> = []
}

extension RecallOnlineRoadPlan {
    /// Faster than a walk between two photos, in m/s: above it a hop opens as a drive.
    static let walkingMetersPerSecond = 2.7
    /// A hop this short in time says nothing of its pace: its two readings are one settling.
    static let jitterSeconds: TimeInterval = 10
    /// The mode a hop opens with when the owner chose none. It is only a first try: the directions
    /// swap a walk and a drive by what fits, and a hop no road fits stays an unknown link.
    ///
    /// A train is opened only by a railway already matched to the hop (`railLine`: both ends by the
    /// track, the line fits the time). What a photo's scene label says never opens one: a label is
    /// wrong too often, and a hop opened as a train with no railway under it is drawn as nothing.
    /// - Parameters:
    ///   - flying: the map draws the hop as a flight (`TaxiHops.flyingMovementIDs`).
    ///   - scenes: scene labels of the photos at either end and on the way.
    ///   - meters: length of the hop through its positions; `seconds`: the time between its ends.
    ///   - walkable: the analysis lists a walk among the hop's alternatives.
    ///   - gap: an unknown interval of the analysis, which lists no alternatives.
    ///   - unused: modes the owner says were not used on this trip; none of them is opened.
    ///   - onWater: the hop lies off the streets with water in its photos (`RecallWaterHops`); it opens
    ///     as a ferry at a boat's speed (faster than a walk), drawn on this Mac through its photos.
    ///   - crossing: the hop lies in one of the trip's crossings on the water (`RecallWaterHops.crossings`):
    ///     a ferry at any pace, since a crossing's time holds the boarding and the wait at the pier.
    ///   - inWalk: the hop is brief and every position of it lies in one walk of the trip
    ///     (`RecallRoadRoutingPlan.walking`): it opens as a walk at any pace, since one step between two coarse fixes says less than the
    ///     walk around it. A vehicle in its photos still opens it as a drive.
    public static func openingMode(railLine: Bool, flying: Bool = false, scenes: [String], meters: Double, seconds: TimeInterval,
                                   walkable: Bool, gap: Bool, unused: Set<TravelMode> = [], onWater: Bool = false,
                                   crossing: Bool = false, inWalk: Bool = false) -> TravelMode {
        let speed = meters / max(1, seconds)
        if railLine, !unused.contains(.rail) { return .rail }
        // A flight is opened by the hop itself (long and fast, or cabin samples joined to such a
        // hop), never by a cabin label on a photo.
        if flying, !unused.contains(.flight) { return .flight }
        // A jump of a few seconds is a reading settling, not a pace: inside a crossing it is the boat too.
        if crossing, !unused.contains(.ferry), speed <= TransportNetworkRouter.maximumMetersPerSecond(.ferry) || seconds <= jitterSeconds {
            return .ferry
        }
        // Faster than a walk: at a walk's pace off the streets is a pier, a beach or a breakwater.
        if onWater, !unused.contains(.ferry), speed > walkingMetersPerSecond,
           speed <= TransportNetworkRouter.maximumMetersPerSecond(.ferry) { return .ferry }
        if scenes.contains("vehicle"), speed > walkingMetersPerSecond { return .road }
        if inWalk, !unused.contains(.walking) { return .walking }
        if speed <= walkingMetersPerSecond, walkable || (gap && meters <= 3_000) { return .walking }
        return .road
    }
    /// The two positions a move is joined by when the owner chose its mode but the plan's own rules
    /// leave it out: its first and last recorded positions in time order (a Timeline interpretation is
    /// not one). Nil when there are not two such positions at different times and places.
    public static func forcedEndpoints(_ points: [TrackObservation]) -> (first: TrackObservation, last: TrackObservation)? {
        let usable = points.filter { $0.origin != .timelineDerived && !$0.coordinate.isNullIsland }
        guard let first = usable.min(by: { ($0.timestamp, $0.id.uuidString) < ($1.timestamp, $1.id.uuidString) }),
              let last = usable.max(by: { ($0.timestamp, $0.id.uuidString) < ($1.timestamp, $1.id.uuidString) }),
              last.timestamp > first.timestamp, GeoMath.distance(first.coordinate, last.coordinate) > 0 else { return nil }
        return (first, last)
    }
    /// Why the plan left a move out, when a mode the owner saves may still join its two ends: a long
    /// gap, a jump too fast for roads, an uncertain position, a move off the roads, or too few usable
    /// positions. Never for a move with a recorded track (the track is drawn as it is), more than
    /// 2,000 positions, a nearby hop, or a move whose positions are not all in the workspace.
    /// `points` are the move's observations, `pointCount` how many it names.
    public static func acceptsForcedMode(points: [TrackObservation], pointCount: Int, skip: RecallRoadRoutingSkip.Reason?) -> Bool {
        guard let skip, [.longGap, .uncertainLocation, .roadTimeConflict, .nonRoadOnly, .insufficientEvidence].contains(skip),
              points.count == pointCount, !points.contains(where: { $0.origin.isTrackEvidence }) else { return false }
        return forcedEndpoints(points) != nil
    }
    /// The owner said how a move was travelled and the plan's rules (a long gap, a jump too fast for
    /// roads, too few or too many positions) left it out: the owner's choice wins. The request joins
    /// the move's first and last photo or record with that mode; the directions then draw it, and a
    /// route that does not fit the time is still drawn, in the inferred style.
    public static func forcedRequest(movementID: UUID, points: [TrackObservation], mode: TravelMode,
                                     identity: String) -> Request? {
        guard RecallUnknownHopText.choices.contains(mode), let ends = forcedEndpoints(points) else { return nil }
        let key = ["forced", identity, movementID.uuidString, mode.rawValue, ends.first.id.uuidString, ends.last.id.uuidString,
            "\(ends.first.timestamp.timeIntervalSince1970)", "\(ends.last.timestamp.timeIntervalSince1970)"].joined(separator: "|")
        return .init(id: FileDigest.sha256(Data(key.utf8)), movementID: movementID, stageID: nil, mode: mode,
            points: [ends.first, ends.last].map { .init(id: $0.id, coordinate: $0.coordinate, time: $0.timestamp, basis: .sourceObservation) },
            exclusions: [], humanSelectedMode: true, start: ends.first.timestamp, end: ends.last.timestamp)
    }
    /// A 기타 move (`RecallOtherMode`): its first and last positions (`forcedEndpoints`) with the mode
    /// `.unknown`, chosen by the owner. The directions draw it on this Mac as a straight inferred line
    /// and never send it anywhere. Nil when the move has no two such positions.
    public static func otherRequest(movementID: UUID, points: [TrackObservation], identity: String) -> Request? {
        guard let ends = forcedEndpoints(points) else { return nil }
        let key = ["other", identity, movementID.uuidString, ends.first.id.uuidString, ends.last.id.uuidString,
            "\(ends.first.timestamp.timeIntervalSince1970)", "\(ends.last.timestamp.timeIntervalSince1970)"].joined(separator: "|")
        return .init(id: FileDigest.sha256(Data(key.utf8)), movementID: movementID, stageID: nil, mode: .unknown,
            points: [ends.first, ends.last].map { .init(id: $0.id, coordinate: $0.coordinate, time: $0.timestamp, basis: .sourceObservation) },
            exclusions: [], humanSelectedMode: true, start: ends.first.timestamp, end: ends.last.timestamp)
    }
}

extension RecallOnlineRoadPlan.Request {
    /// A 기타 move's request (`RecallOnlineRoadPlan.otherRequest`): the owner's choice, with no mode the app knows.
    public var isOther: Bool { humanSelectedMode && mode == .unknown }
}
