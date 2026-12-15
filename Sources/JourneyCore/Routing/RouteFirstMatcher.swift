import Foundation

/// Where the chosen route puts one photo. `recorded` is never changed; `placed` is inferred.
public struct RouteFirstPlacement: Codable, Equatable, Sendable {
    public enum Basis: String, Codable, Sendable {
        /// The journey's start or destination, on the road the route leaves from or reaches (when that is
        /// within `maximumPlacementMeters`; otherwise it is `unplaced` and the route reports the gap).
        case anchor
        /// A photo the route was made to pass.
        case via
        /// A position the owner set or trusts, which the route passes. `placed` is where the route meets
        /// it, for cutting the route; the photo itself stays where the owner has it.
        case ownerVia
        /// The nearest point of the route that keeps the photos in time order.
        case projected
        /// A weak position, put where its time falls between its firm neighbours along the route.
        case timeInterpolated
        /// Too far from the route (or out of order): left where it was recorded.
        case unplaced
    }
    public let observationID: UUID
    public let recorded: GeoCoordinate
    public let placed: GeoCoordinate?
    /// Metres from the start of the journey's route.
    public let alongMeters: Double?
    /// Where the route is cut for this photo's time when a movement begins or ends with it: its place
    /// when it has one, else where its time falls between the placed photos either side. The photo
    /// itself is not moved there.
    public var cutMeters: Double? = nil
    public let movedMeters: Double?
    public let basis: Basis
    public let weakRule: RouteFirstWeakPosition.Rule?
}

/// A movement's own slice of a journey's route, sharing its boundary positions with its neighbours.
public struct RouteFirstPiece: Equatable, Sendable {
    public let movementID: UUID
    public let geometry: [GeoCoordinate]
    public let wayIDs: [Int64]
    public let distanceMeters: Double
    public let placements: [RouteFirstPlacement]
    /// The least time the slice takes at the speeds the journey was judged by (`Route.cumulativeSeconds`).
    public var minimumSeconds = 0.0
    /// The walks at its ends that are part of `geometry` (`RouteFirstResult.Route.accessStartMeters`); nil when none.
    public var accessWalk: NetworkPath.AccessWalk? = nil

    /// Slices of one movement from journeys that follow one another at a photo, as one slice: each
    /// begins where the one before ends, so the shared photo is kept once.
    static func joined(_ pieces: [RouteFirstPiece]) -> RouteFirstPiece? {
        guard let first = pieces.first else { return nil }
        var geometry = first.geometry, ways = first.wayIDs, placements = first.placements
        for piece in pieces.dropFirst() {
            let rest = geometry.last.flatMap { last in piece.geometry.first.map { GeoMath.distance(last, $0) < 1 } } == true
                ? Array(piece.geometry.dropFirst()) : piece.geometry
            geometry += rest
            ways += ways.last == piece.wayIDs.first ? Array(piece.wayIDs.dropFirst()) : piece.wayIDs
            placements += piece.placements.filter { placed in !placements.contains { $0.observationID == placed.observationID } }
        }
        var joined = RouteFirstPiece(movementID: first.movementID, geometry: geometry, wayIDs: ways,
            distanceMeters: pieces.reduce(0) { $0 + $1.distanceMeters }, placements: placements,
            minimumSeconds: pieces.reduce(0) { $0 + $1.minimumSeconds })
        let start = first.accessWalk?.startMeters ?? 0, end = pieces[pieces.count - 1].accessWalk?.endMeters ?? 0
        // The walks where one slice meets the next: the walk ending one and the walk starting the next,
        // which meet at their shared photo, are one walk.
        var inner: [NetworkPath.AccessWalk.Inner] = [], offset = 0.0
        for (index, piece) in pieces.enumerated() {
            if index > 0, let walked = piece.accessWalk?.startMeters, walked > 0 {
                if let last = inner.last, abs(last.alongMeters + last.meters - offset) < 1 {
                    inner[inner.count - 1] = .init(alongMeters: last.alongMeters, meters: last.meters + walked)
                } else {
                    inner.append(.init(alongMeters: offset, meters: walked))
                }
            }
            offset += piece.distanceMeters
            if index < pieces.count - 1, let walked = piece.accessWalk?.endMeters, walked > 0 {
                inner.append(.init(alongMeters: offset - walked, meters: walked))
            }
        }
        if start > 0 || end > 0 || !inner.isEmpty { joined.accessWalk = .init(startMeters: start, endMeters: end, inner: inner) }
        return joined
    }
}

public struct RouteFirstResult: Sendable {
    public enum Failure: String, Codable, Sendable {
        /// No road of this mode within reach of the start, the destination or a position the owner set.
        case noNetworkNearAnchor
        /// The network does not join them.
        case disconnected
        case searchLimit
        /// No candidate can be travelled in the recorded time.
        case infeasibleTime
        /// Too many firm photos stay far from the best route.
        case photosDisagree
        /// The best route is far longer than the photos account for.
        case wrinkle
        /// No photo between the anchors lies on the route, and it is too long to take on trust.
        case noEvidence
    }
    /// What stands behind a confident route.
    public enum Evidence: String, Codable, Sendable {
        /// Photos between the anchors lie on it.
        case photos
        /// Only its two ends: the network's best way between them, which no photo confirms.
        case anchorsOnly
    }
    public struct Route: Sendable {
        public let geometry: [GeoCoordinate]
        /// The way of each segment of `geometry`.
        public let wayIDs: [Int64]
        public let cumulativeMeters: [Double]
        public let distanceMeters: Double
        public let minimumSeconds: Double
        public let viaObservationIDs: [UUID]
        public let score: Double
        public let voters: Int
        public let outliers: Int
        public let outOfOrder: Int
        public let lateLegs: Int
        /// Length of the line through the start, the firm photos and the destination.
        public let photoOrderMeters: Double
        /// Firm photos between the anchors that lie on the route, in order.
        public var supporters = 0
        /// How far the route begins from where the start was recorded, and ends from the destination.
        /// The route says nothing about that stretch: the caller draws it as an unconfirmed link.
        public var startGapMeters = 0.0
        public var endGapMeters = 0.0
        /// Mean distance of the anchors and the firm photos from the route, as recorded.
        public var meanResidualMeters = 0.0
        /// Stretches between two placed photos that the mode cannot cover in the time between them.
        public var impossibleLegs = 0
        /// The longest stretch with no placed photo on it (the whole route when only its ends stand
        /// behind it). The caller may draw a long one more faintly: nothing confirms the road there.
        public var longestUnsupportedMeters = 0.0
        /// The least time to each point of `geometry` at the speeds the route was judged by: the mode's
        /// ceiling, and for driving the road-class estimate with `speedTolerance`.
        public var cumulativeSeconds: [Double] = []
        /// Metres of the walk drawn at the start, from the start photo to the road the ride begins on, and
        /// at the end (`AccessLegs`); part of `geometry`. Its segments carry way id 0 in `wayIDs`: no road.
        public var accessStartMeters = 0.0
        public var accessEndMeters = 0.0

        /// The least time to a point this far along, under `cumulativeSeconds`.
        public func seconds(at alongMeters: Double) -> Double {
            guard cumulativeSeconds.count == cumulativeMeters.count, let upper = cumulativeMeters.firstIndex(where: { $0 >= alongMeters }) else {
                return cumulativeSeconds.last ?? 0
            }
            guard upper > 0 else { return 0 }
            let span = cumulativeMeters[upper] - cumulativeMeters[upper - 1]
            let fraction = span > 0 ? (alongMeters - cumulativeMeters[upper - 1]) / span : 0
            return cumulativeSeconds[upper - 1] + fraction * (cumulativeSeconds[upper] - cumulativeSeconds[upper - 1])
        }

        public func coordinate(at alongMeters: Double) -> GeoCoordinate? {
            guard let upper = cumulativeMeters.firstIndex(where: { $0 >= alongMeters }) else { return geometry.last }
            guard upper > 0 else { return geometry.first }
            let span = cumulativeMeters[upper] - cumulativeMeters[upper - 1]
            guard span > 0 else { return geometry[upper] }
            return GeoMath.interpolate(geometry[upper - 1], geometry[upper], fraction: max(0, min(1, (alongMeters - cumulativeMeters[upper - 1]) / span)))
        }
    }
    public let journeyID: Int
    public let mode: RouteFirstMode
    /// Nil when there is a confident route. Otherwise the caller draws the dashed photo-order line or
    /// the faint unconfirmed link; `route` then holds the rejected best for inspection only.
    public let failure: Failure?
    public let route: Route?
    /// Empty unless confident.
    public let placements: [RouteFirstPlacement]
    public let candidatesScored: Int
    /// With `noNetworkNearAnchor`: the first and last firm positions that do have a road within reach.
    /// The stretch between them can be navigated on its own; outside it the network is absent.
    public var reachable: (first: UUID, last: UUID)? = nil
    /// When the route fails on one stretch (it cannot be travelled in its time, it is a wrinkle for the
    /// line between its two photos, or a photo inside it is never reached): the placed photos at its two
    /// ends. The journey either side can be navigated on its own, and that stretch falls back alone.
    public var brokenLeg: (first: UUID, last: UUID)? = nil
    /// With `noEvidence`: the route was refused for its shape alone, a short road only its ends stand
    /// behind that pivots where no photo is (`RouteFirstParameters.refusesUnconfirmedPivots`). The area
    /// joins the ends; a coarser area without its streets would only find a way farther round.
    public var pivots = false
    /// The route was refused for its shape: far longer than the photos account for (`wrinkle`, or with
    /// `noEvidence` long for the line between two ends alone), or it `pivots`. The network joins the
    /// photos, only by a way nobody was seen on; a walk so refused is not handed to a drive
    /// (`RouteFirstMatcher.preferred`), whose shorter road says only that a road is there.
    public var refusedForShape = false
    public var isConfident: Bool { failure == nil && route != nil }

    /// The same outcome, route, placements and named stretches (for the self-checks).
    func agrees(with other: RouteFirstResult) -> Bool {
        func same(_ a: Route?, _ b: Route?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            return a.geometry == b.geometry && a.wayIDs == b.wayIDs && a.cumulativeMeters == b.cumulativeMeters
                && a.distanceMeters == b.distanceMeters && a.minimumSeconds == b.minimumSeconds && a.viaObservationIDs == b.viaObservationIDs
                && a.score == b.score && a.voters == b.voters && a.outliers == b.outliers && a.outOfOrder == b.outOfOrder
                && a.lateLegs == b.lateLegs && a.photoOrderMeters == b.photoOrderMeters && a.supporters == b.supporters
                && a.startGapMeters == b.startGapMeters && a.endGapMeters == b.endGapMeters && a.meanResidualMeters == b.meanResidualMeters
                && a.impossibleLegs == b.impossibleLegs && a.longestUnsupportedMeters == b.longestUnsupportedMeters
                && a.cumulativeSeconds == b.cumulativeSeconds && a.accessStartMeters == b.accessStartMeters
                && a.accessEndMeters == b.accessEndMeters
        }
        return journeyID == other.journeyID && mode == other.mode && failure == other.failure && same(route, other.route)
            && placements == other.placements && candidatesScored == other.candidatesScored
            && reachable?.first == other.reachable?.first && reachable?.last == other.reachable?.last
            && brokenLeg?.first == other.brokenLeg?.first && brokenLeg?.last == other.brokenLeg?.last
            && pivots == other.pivots && refusedForShape == other.refusedForShape
    }
    public var evidence: Evidence? { isConfident ? ((route?.supporters ?? 0) > 0 ? .photos : .anchorsOnly) : nil }

    /// The slice of the route between the first and last position of a movement. A boundary photo that
    /// was not placed still cuts the route, where its time falls. Nil when the journey has no confident
    /// route or does not hold both ends of the movement.
    ///
    /// `startingAt` begins the slice earlier along the route: where the movement before it ended, when
    /// the journey travelled on between the two and no movement of the analysis holds that stretch (a
    /// stale fix made it look like a stay).
    public func piece(for movement: MovementCandidate, startingAt earlier: Double? = nil) -> RouteFirstPiece? {
        guard let firstID = movement.pointIDs.first, let lastID = movement.pointIDs.last else { return nil }
        return piece(for: movement, from: firstID, to: lastID, startingAt: earlier)
    }

    /// The slice between two positions this journey holds, for a movement that begins or ends at
    /// another: the later photo of a burst the journey starts at, or a cut inside the movement.
    public func piece(for movement: MovementCandidate, from firstID: UUID, to lastID: UUID, startingAt earlier: Double? = nil) -> RouteFirstPiece? {
        guard isConfident, let route else { return nil }
        let byID = Dictionary(placements.map { ($0.observationID, $0) }, uniquingKeysWith: { first, _ in first })
        guard let own = byID[firstID]?.cutMeters, let to = byID[lastID]?.cutMeters, to >= own else { return nil }
        let from = earlier.map { min($0, own) } ?? own
        guard let start = route.coordinate(at: from), let end = route.coordinate(at: to) else { return nil }
        var geometry = [start], ways: [Int64] = []
        for index in route.cumulativeMeters.indices where route.cumulativeMeters[index] > from && route.cumulativeMeters[index] < to {
            geometry.append(route.geometry[index])
        }
        geometry.append(end)
        for segment in route.wayIDs.indices where route.cumulativeMeters[segment + 1] > from && route.cumulativeMeters[segment] < to {
            ways.append(route.wayIDs[segment])
        }
        var piece = RouteFirstPiece(movementID: movement.id, geometry: geometry, wayIDs: ways, distanceMeters: to - from,
            placements: movement.pointIDs.compactMap { byID[$0] }, minimumSeconds: max(0, route.seconds(at: to) - route.seconds(at: from)))
        // The parts of the route's walks this slice holds.
        let walkIn = max(0, min(to, route.accessStartMeters) - from)
        let walkOut = max(0, to - max(from, route.distanceMeters - route.accessEndMeters))
        if walkIn > 0 || walkOut > 0 { piece.accessWalk = .init(startMeters: walkIn, endMeters: walkOut) }
        return piece
    }

    /// How far along the route a movement's slice ends.
    public func endMeters(of movement: MovementCandidate) -> Double? {
        guard isConfident, let lastID = movement.pointIDs.last else { return nil }
        return placements.first { $0.observationID == lastID }?.cutMeters
    }
}

/// Navigate first, then let the photos vote. Deterministic and rule-based: the same journey over the
/// same network always gives the same result.
public enum RouteFirstMatcher {
    /// The result to keep of one journey navigated in its own mode first and then in its alternate.
    /// Without `comparing`, the alternate is only for a journey its own mode finds no way for at all.
    /// With it, both were navigated and the photos choose: the alternate wins when its route lies
    /// nearer the recorded positions by more than `modeMarginMeters` on average.
    /// A route that stops short of an anchor gives way to the other mode's when that one reaches both:
    /// a slow stretch whose photo stands on a road nobody may walk was not walked from there.
    /// A journey planned as a walk (`walked`, with `keepsFailedWalks`) gives way only in those two cases:
    /// a walking match that fails stays failed, and the stretch falls back on its photo order. A drive
    /// near photos taken at a walk's pace says only that a road is there, not that anyone drove it.
    /// So too, whatever the plan, a walk refused for its shape (`refusedForShape`): the footpaths join
    /// the photos, only by a way nobody was seen on.
    /// With `seen` (the photos' scenes show the first mode) the other must lie nearer by more than
    /// side-of-road error (`residualScaleMeters`) instead, and a seen mode that could not be travelled in
    /// the time gives way unless its own route lies nearer the photos: a seen walk that one jittery
    /// fix hurries is cut around that step (`brokenLeg`), not drawn as a confident drive.
    public static func preferred(_ results: [RouteFirstResult], comparing: Bool, walked: Bool = false, seen: Bool = false,
                                 parameters: RouteFirstParameters = .init()) -> RouteFirstResult? {
        guard let first = results.first else { return nil }
        let keepsWalk = (walked && parameters.keepsFailedWalks) || keepsShapedWalk(first)
        // The walk found nothing to try at all: its alternate is not taken in its place either.
        if keepsWalk, first.mode != .walking { return nil }
        guard let other = results.dropFirst().first else { return first }
        if comparing, first.isConfident, other.isConfident, let own = first.route, let others = other.route {
            let margin = seen ? parameters.residualScaleMeters : parameters.modeMarginMeters
            return others.meanResidualMeters + margin < own.meanResidualMeters ? other : first
        }
        if first.isConfident, other.isConfident, stopsShort(first, parameters: parameters), !stopsShort(other, parameters: parameters) { return other }
        if first.isConfident || keepsWalk { return first }
        let noWay = [.disconnected, .noNetworkNearAnchor].contains(first.failure)
        // Too fast for the seen mode is the speeds speaking, unless the seen mode's route lies nearer the
        // photos than the other's: then one hurried step (a jittery fix) is cut out, drawn as
        // unconfirmed, and the rest kept.
        let seenFitsBetter = (first.route?.meanResidualMeters ?? .infinity) < (other.route?.meanResidualMeters ?? .infinity)
        let standsIn = noWay || (comparing && !(seen && first.failure == .infeasibleTime && seenFitsBetter))
        if other.isConfident, standsIn { return other }
        return first.route == nil && other.route != nil ? other : first
    }

    /// Whether the alternate mode is worth navigating once the journey's own mode gave `result`.
    /// For a journey planned as a walk (`walked`) only a confident walking route can give way to it.
    public static func asksAlternate(after result: RouteFirstResult?, comparing: Bool, walked: Bool = false,
                                     parameters: RouteFirstParameters = .init()) -> Bool {
        if let result, keepsShapedWalk(result) { return false }
        if walked, parameters.keepsFailedWalks {
            guard let result, result.isConfident else { return false }
            return comparing || stopsShort(result, parameters: parameters)
        }
        guard let result else { return true }
        return comparing || stopsShort(result, parameters: parameters)
            || (!result.isConfident && [.disconnected, .noNetworkNearAnchor].contains(result.failure))
    }

    /// A walking match refused for its shape: it keeps the stretch on foot, falling back on its photo order.
    static func keepsShapedWalk(_ result: RouteFirstResult) -> Bool {
        result.mode == .walking && !result.isConfident && result.refusedForShape
    }

    /// A confident route that begins or ends farther from its anchor than a photo is ever placed
    /// (`maximumPlacementMeters`): no way of its mode comes nearer to where that photo was taken.
    static func stopsShort(_ result: RouteFirstResult, parameters: RouteFirstParameters) -> Bool {
        guard result.isConfident, let route = result.route else { return false }
        return max(route.startGapMeters, route.endGapMeters) > parameters.maximumPlacementMeters
    }

    /// The snap index a journey of this mode is navigated over. Rail and ferry see only their own ways.
    public static func index(network: RoadNetwork, mode: RouteFirstMode) throws -> NetworkSnapper.Index {
        if let transport = mode.transportMode {
            return try NetworkSnapper.Index(network: TransportNetworkRouter.topology(in: network, mode: transport),
                mode: .driving, selection: .componentCoverage)
        }
        return try NetworkSnapper.Index(network: network, mode: mode.roadMode, selection: .componentCoverage)
    }

    /// What every journey of one mode over one network shares: the snap index and the routing graph,
    /// both built once. A journey lays only its own snap points over the graph, so the cost of a
    /// journey no longer grows with the size of the area it lies in.
    public struct Prepared: Sendable {
        public let mode: RouteFirstMode
        let index: NetworkSnapper.Index
        let navigator: RoadRouter.Navigator
        public init(index: NetworkSnapper.Index, mode: RouteFirstMode) throws {
            self.index = index; self.mode = mode
            navigator = try RoadRouter.Navigator(network: index.indexedNetwork, mode: mode.roadMode, speedOverride: mode.speedOverride)
        }
    }

    public static func prepare(network: RoadNetwork, mode: RouteFirstMode) throws -> Prepared {
        try Prepared(index: index(network: network, mode: mode), mode: mode)
    }

    /// One journey over an index alone: the graph is built for this call.
    public static func match(_ journey: RouteFirstJourney, index: NetworkSnapper.Index, parameters: RouteFirstParameters = .init(),
                             fixedStart: GeoCoordinate? = nil, fixedEnd: GeoCoordinate? = nil) throws -> RouteFirstResult {
        try match(journey, prepared: Prepared(index: index, mode: journey.mode), parameters: parameters, fixedStart: fixedStart, fixedEnd: fixedEnd)
    }

    /// - Parameters:
    ///   - prepared: the index and graph of the journey's mode (one of another mode is built again).
    ///   - fixedStart: where an earlier journey placed this journey's start, so one photo has one
    ///     position on both sides. The route begins exactly there when this mode's network has that
    ///     point and a confident route leaves it; otherwise the start is found afresh.
    ///   - fixedEnd: the same for the destination, from the journey after this one.
    ///
    /// A ride the owner chose, or the ride of a walk too fast to be one (`RouteFirstJourney.walksToRoad`), is
    /// judged by its time, not by the straight line (`RouteFirstParameters.judgingByTime`). When its start or
    /// end photo stands off the roads it may use, beside a way open on foot, it walks there (`AccessLegs`).
    public static func match(_ journey: RouteFirstJourney, prepared given: Prepared, parameters: RouteFirstParameters = .init(),
                             fixedStart: GeoCoordinate? = nil, fixedEnd: GeoCoordinate? = nil) throws -> RouteFirstResult {
        let judged = journey.judgesRideByTime ? parameters.judgingByTime() : parameters
        if journey.judgesRideByTime, parameters.walksToRides,
           let walked = try matchWalkingToRoad(journey, prepared: given, parameters: judged, fixedStart: fixedStart, fixedEnd: fixedEnd) {
            return walked
        }
        return try match(journey, prepared: given, parameters: judged, fixedStart: fixedStart, fixedEnd: fixedEnd, settingAside: judged.setsAsideUnreachableFixes)
    }

    /// The ride of `journey` between the roads it boards and leaves, with the walks from its start photo and
    /// to its end photo drawn as part of its route; nil when neither end wants a walk, none fits, or the
    /// ride between them is not confident (the plain match is then made).
    static func matchWalkingToRoad(_ journey: RouteFirstJourney, prepared given: Prepared, parameters: RouteFirstParameters,
                                   fixedStart: GeoCoordinate?, fixedEnd: GeoCoordinate?) throws -> RouteFirstResult? {
        let prepared = given.mode == journey.mode ? given : try Prepared(index: given.index, mode: journey.mode)
        let firm = journey.firmPoints
        guard firm.count >= 2, let first = firm.first, let last = firm.last, journey.elapsedSeconds > 0,
              fixedStart == nil || fixedEnd == nil else { return nil }
        let outcome = try AccessLegs.plan(vehicleIndex: prepared.index, vehicleNavigator: prepared.navigator, from: first.coordinate,
            to: last.coordinate, availableSeconds: last.timestamp.timeIntervalSince(first.timestamp),
            vehicleSnapMeters: parameters.anchorSnapRadii.max() ?? 250, walks: (fixedStart == nil, fixedEnd == nil), forcing: journey.walksToRoad)
        guard case .planned(let plan) = outcome, let board = plan.drive.first, let alight = plan.drive.last else { return nil }
        let ride = try match(journey, prepared: given, parameters: parameters, fixedStart: plan.walksAtStart ? board : fixedStart,
            fixedEnd: plan.walksAtEnd ? alight : fixedEnd, settingAside: parameters.setsAsideUnreachableFixes)
        guard ride.isConfident, var route = ride.route, let begins = route.geometry.first, let ends = route.geometry.last,
              !plan.walksAtStart || GeoMath.distance(begins, board) < 1, !plan.walksAtEnd || GeoMath.distance(ends, alight) < 1 else { return nil }
        // The walks join the ride's line; a walk too short to draw leaves the faint join to the photo.
        func length(_ line: [GeoCoordinate]) -> Double { zip(line, line.dropFirst()).reduce(0) { $0 + GeoMath.distance($1.0, $1.1) } }
        let before = plan.walksAtStart ? plan.startWalk : [], after = plan.walksAtEnd ? plan.endWalk : []
        let lead = length(before), tail = length(after)
        // Walks too short to draw: the owner's ride is matched plainly; the ride of a walk too fast to be one is
        // this ride, from the kerb to the kerb, with the faint joins to its photos.
        guard lead > 0 || tail > 0 else { return journey.walksToRoad ? ride : nil }
        var geometry = Array(before.dropLast()), ways = [Int64](repeating: 0, count: max(0, before.count - 1))
        var meters: [Double] = [], seconds: [Double] = []
        for (index, point) in before.dropLast().enumerated() {
            let gone = index == 0 ? 0 : meters[index - 1] + GeoMath.distance(before[index - 1], point)
            meters.append(gone); seconds.append(gone / AccessLegs.walkingMetersPerSecond)
        }
        let rideSeconds = route.cumulativeSeconds.count == route.cumulativeMeters.count ? route.cumulativeSeconds : route.cumulativeMeters.map { _ in 0 }
        let leadSeconds = lead / AccessLegs.walkingMetersPerSecond
        geometry += route.geometry; ways += route.wayIDs
        meters += route.cumulativeMeters.map { $0 + lead }; seconds += rideSeconds.map { $0 + leadSeconds }
        for point in after.dropFirst() {
            meters.append(meters[meters.count - 1] + GeoMath.distance(geometry[geometry.count - 1], point))
            seconds.append(seconds[seconds.count - 1] + GeoMath.distance(geometry[geometry.count - 1], point) / AccessLegs.walkingMetersPerSecond)
            geometry.append(point); ways.append(0)
        }
        var walked = RouteFirstResult.Route(geometry: geometry, wayIDs: ways, cumulativeMeters: meters, distanceMeters: meters[meters.count - 1],
            minimumSeconds: route.minimumSeconds + (lead + tail) / AccessLegs.walkingMetersPerSecond, viaObservationIDs: route.viaObservationIDs,
            score: route.score, voters: route.voters, outliers: route.outliers, outOfOrder: route.outOfOrder, lateLegs: route.lateLegs,
            photoOrderMeters: route.photoOrderMeters, supporters: route.supporters, impossibleLegs: route.impossibleLegs,
            longestUnsupportedMeters: route.longestUnsupportedMeters, cumulativeSeconds: seconds)
        walked.startGapMeters = GeoMath.distance(first.coordinate, geometry[0])
        walked.endGapMeters = GeoMath.distance(last.coordinate, geometry[geometry.count - 1])
        walked.meanResidualMeters = route.meanResidualMeters
        walked.accessStartMeters = lead; walked.accessEndMeters = tail
        route = walked
        let total = route.distanceMeters
        // Every photo keeps its place on the ride, further along by the walk before it; the start and end
        // photos stand where their walks begin and end.
        let placements = ride.placements.map { placement -> RouteFirstPlacement in
            func moved(_ along: Double?) -> Double? { along.map { $0 + lead } }
            if placement.observationID == first.id, lead > 0 || plan.walksAtStart {
                let placed = geometry[0]
                return RouteFirstPlacement(observationID: placement.observationID, recorded: placement.recorded, placed: placed, alongMeters: 0,
                    cutMeters: 0, movedMeters: GeoMath.distance(placement.recorded, placed), basis: .anchor, weakRule: placement.weakRule)
            }
            if placement.observationID == last.id, tail > 0 || plan.walksAtEnd {
                let placed = geometry[geometry.count - 1]
                return RouteFirstPlacement(observationID: placement.observationID, recorded: placement.recorded, placed: placed, alongMeters: total,
                    cutMeters: total, movedMeters: GeoMath.distance(placement.recorded, placed), basis: .anchor, weakRule: placement.weakRule)
            }
            var shifted = RouteFirstPlacement(observationID: placement.observationID, recorded: placement.recorded, placed: placement.placed,
                alongMeters: moved(placement.alongMeters), cutMeters: nil, movedMeters: placement.movedMeters, basis: placement.basis, weakRule: placement.weakRule)
            shifted.cutMeters = moved(placement.cutMeters)
            return shifted
        }
        var result = RouteFirstResult(journeyID: ride.journeyID, mode: ride.mode, failure: nil, route: route, placements: placements,
            candidatesScored: ride.candidatesScored)
        result.reachable = ride.reachable; result.brokenLeg = ride.brokenLeg; result.pivots = ride.pivots; result.refusedForShape = ride.refusedForShape
        return result
    }

    /// `settingAside`: a ride that fails only on one device's lone position no road reaches in its time
    /// is matched once more without it (`RouteFirstParameters.setsAsideUnreachableFixes`).
    static func match(_ journey: RouteFirstJourney, prepared given: Prepared, parameters: RouteFirstParameters,
                      fixedStart: GeoCoordinate?, fixedEnd: GeoCoordinate?, settingAside: Bool, width: Int = RoutingTuning.workers) throws -> RouteFirstResult {
        let prepared = given.mode == journey.mode ? given : try Prepared(index: given.index, mode: journey.mode)
        let index = prepared.index
        func failed(_ failure: RouteFirstResult.Failure, _ route: RouteFirstResult.Route? = nil, scored: Int = 0) -> RouteFirstResult {
            RouteFirstResult(journeyID: journey.id, mode: journey.mode, failure: failure, route: route, placements: [], candidatesScored: scored)
        }
        let firm = journey.firmPoints
        guard firm.count >= 2, let first = firm.first, let last = firm.last, journey.elapsedSeconds > 0 else { return failed(.disconnected) }
        let between = Array(firm.dropFirst().dropLast())
        let hardIndexes = Set(between.indices.filter { journey.hardViaIDs.contains(between[$0].id) })
        // Lone positions of a ride whose via point was refused only because every road that reaches them
        // misses the recorded time, while the route past them fits it: in the last attempt made.
        let mayFindUnreachable = settingAside && journey.mode != .walking && !journey.comparesModes && !journey.lonePositions.isEmpty
        var unreachable = Set<UUID>()

        /// - Parameters:
        ///   - forced: photos that must have road choices of their own, whatever the thinning.
        ///   - unreachable: this attempt's lone positions no road reaches in their time.
        ///   - ahead: for an attempt made ahead of need: `abandoned` once it will not be used, after which
        ///     it throws `CancellationError` as soon as it looks; `searchCancelled` is what its splices and
        ///     searches stop for in place of the task's cancellation (that, or `abandoned`), so that an
        ///     attempt that is used stops where it would have on the task's own thread.
        /// - Returns: the result, and the photos far from its route that had no road choices.
        func attempt(_ radius: Double, forced: Set<Int>, fixed: GeoCoordinate?, fixedLast: GeoCoordinate?, unreachable: inout Set<UUID>,
                     ahead: (abandoned: () -> Bool, searchCancelled: () -> Bool)? = nil) throws -> (result: RouteFirstResult, wanted: [Int]) {
            func checkStop() throws { if let ahead, ahead.abandoned() { throw CancellationError() } }
            let stop = ahead?.searchCancelled
            unreachable.removeAll()
            try checkStop()
            // Photos given road choices of their own: every position the owner set, the forced ones, and
            // the rest thinned evenly.
            var attachedIndexes = hardIndexes.union(forced)
            let rest = between.indices.filter { !attachedIndexes.contains($0) }
            let room = max(0, parameters.maximumAttachedPhotos - attachedIndexes.count)
            if rest.count <= room { attachedIndexes.formUnion(rest) }
            else if room > 0 { for slot in 0..<room { attachedIndexes.insert(rest[slot * rest.count / room]) } }
            let attached = attachedIndexes.sorted()
            let coordinates = [fixed ?? first.coordinate] + attached.map { between[$0].coordinate } + [fixedLast ?? last.coordinate]
            let lastSlot = coordinates.count - 1

            var radii: [Int: Double] = [0: fixed == nil ? radius : 1, lastSlot: fixedLast == nil ? radius : 1]
            for (slot, index) in attached.enumerated() {
                radii[slot + 1] = hardIndexes.contains(index) ? radius : max(parameters.viaSnapMeters, parameters.offNetworkMeters)
            }
            // Off the task's thread, the splice stops where it would have on it: for `searchCancelled`.
            let attachment = try index.splice(coordinates, maximumDistance: min(parameters.viaSnapMeters, radius), wideningWays: radii, limit: 6,
                                              isCancelled: stop ?? { Task.isCancelled })
            /// The road choices of a waypoint. A photo with a road beside it is not offered the farther ones
            /// it was looked up on: those only say how far off the network a photo is.
            func choices(_ slot: Int) -> [Int64: Double] {
                var snaps = attachment.snaps[slot]
                if (slot == 0 && fixed != nil) || (slot == lastSlot && fixedLast != nil) { snaps = snaps.filter { $0.distanceMeters <= 1 } }
                else if slot == 0 || slot == lastSlot { snaps = snaps.filter { $0.distanceMeters <= radius } }
                else if !hardIndexes.contains(attached[slot - 1]), snaps.contains(where: { $0.distanceMeters <= parameters.viaSnapMeters }) {
                    snaps = snaps.filter { $0.distanceMeters <= parameters.viaSnapMeters }
                }
                return Dictionary(snaps.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min)
            }
            let hardVoters = attached.filter(hardIndexes.contains)
            let hardSlots = attached.enumerated().filter { hardIndexes.contains($0.element) }.map { $0.offset + 1 }
            guard !choices(0).isEmpty, !choices(lastSlot).isEmpty, hardSlots.allSatisfy({ !choices($0).isEmpty }) else {
                var result = failed(.noNetworkNearAnchor)
                let ids = [first.id] + attached.map { between[$0].id } + [last.id]
                let near = ids.indices.filter { slot in
                    attachment.snaps[slot].contains { $0.distanceMeters <= (slot == 0 || slot == lastSlot ? radius : parameters.viaSnapMeters) }
                }
                if fixed == nil, fixedLast == nil, let from = near.first, let to = near.last, from < to, from > 0 || to < lastSlot {
                    result.reachable = (ids[from], ids[to])
                }
                return (result, [])
            }
            try checkStop()
            let navigator = try prepared.navigator.spliced(attachment, isCancelled: stop ?? { Task.isCancelled })
            let objectives: [RoadRouter.Navigator.Objective] = journey.mode == .driving ? [.time, .distance] : [.distance]
            let reversal = journey.mode == .walking || journey.mode == .cycling ? 0 : parameters.reversalMeters
            let plane = RouteFirstPlane(origin: first.coordinate)
            let voters = between.map { (point: $0, xy: plane.point($0.coordinate)) }
            let photoOrder = zip(firm, firm.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0.coordinate, $1.1.coordinate) }

            var limitReached = false
            func navigate(_ slots: [Int], _ objective: RoadRouter.Navigator.Objective,
                          penalties: [RoadRouter.Navigator.EdgeKey: Double] = [:]) throws -> RoadRouter.Navigator.Route? {
                do {
                    guard let stop else {
                        return try navigator.route(through: slots.map(choices), objective: objective, snapWeight: parameters.snapWeight,
                            reversalMeters: reversal, penalties: penalties, maximumVisitedStates: parameters.maximumVisitedStates)
                    }
                    return try navigator.route(through: slots.map(choices), objective: objective, snapWeight: parameters.snapWeight,
                        reversalMeters: reversal, penalties: penalties, maximumVisitedStates: parameters.maximumVisitedStates, isCancelled: stop)
                } catch is RoadRouter.SearchLimitExceeded { limitReached = true; return nil }
            }
            /// The route through `slots` under every objective, in their order: the searches run side by
            /// side and are taken as one after the other would have given them.
            func navigateEach(_ slots: [Int]) throws -> [RoadRouter.Navigator.Route?] {
                guard objectives.count > 1 else { return try objectives.map { try navigate(slots, $0) } }
                let found = try navigateEach(several: [slots])[0]!
                if found.limited { limitReached = true }
                return found.routes
            }
            /// `navigateEach` of several waypoint lists, all searches side by side, without noting the limit:
            /// each list's routes in objective order and whether a search of it reached the limit. The first
            /// list's error is thrown; a later list whose search failed otherwise is nil.
            func navigateEach(several lists: [[Int]]) throws -> [(routes: [RoadRouter.Navigator.Route?], limited: Bool)?] {
                let searches = lists.indices.flatMap { list in objectives.map { (list, $0) } }
                let throughs = lists.map { $0.map(choices) }
                // A search on a helper thread stops for the calling task's cancellation, as it would on its thread.
                let found = try withUnsafeCurrentTask { task in
                    try ParallelWork.orderedMap(searches, width: searches.count, observesTask: false) { list, objective -> (RoadRouter.Navigator.Route?, Bool)? in
                        do {
                            return (try navigator.route(through: throughs[list], objective: objective, snapWeight: parameters.snapWeight,
                                reversalMeters: reversal, maximumVisitedStates: parameters.maximumVisitedStates,
                                isCancelled: stop ?? { task?.isCancelled ?? false }), false)
                        } catch is RoadRouter.SearchLimitExceeded { return (nil, true) }
                        catch where list > 0 { return nil }
                    }
                }
                return lists.indices.map { list in
                    let mine = found[list * objectives.count..<(list + 1) * objectives.count]
                    guard mine.allSatisfy({ $0 != nil }) else { return nil }
                    return (mine.map { $0!.0 }, mine.contains { $0!.1 })
                }
            }
            // How far each voter is from any road at all. That much is the network's absence, not disagreement.
            var allowance = Array(repeating: 0.0, count: voters.count), nearestRoad: [Int: Double] = [:]
            for (slot, voter) in attached.enumerated() {
                let nearest = attachment.snaps[slot + 1].map(\.distanceMeters).min()
                nearestRoad[voter] = nearest
                allowance[voter] = nearest ?? max(parameters.viaSnapMeters, parameters.offNetworkMeters)
            }
            func evaluated(_ route: RoadRouter.Navigator.Route) -> Evaluation? {
                Evaluation(route: route, navigator: navigator, plane: plane, voters: voters, allowance: allowance, journey: journey, parameters: parameters, width: width)
            }
            /// `evaluated` of each route, in their order. Each reads only the route and the photos, so two or
            /// more large enough are weighed side by side; the self-check weighs them in turn and compares.
            func evaluatedEach(_ routes: [RoadRouter.Navigator.Route]) -> [Evaluation?] {
                let pairs = routes.reduce(0) { $0 + $1.nodeIDs.count } * (voters.count + 1)
                guard width > 1, routes.count > 1, pairs >= Evaluation.parallelScanPairs,
                      let weighed = try? ParallelWork.orderedMap(routes, width: min(width, routes.count), observesTask: false, evaluated)
                else { return routes.map(evaluated) }
                if RoutingTuning.verifies {
                    let plain = routes.map(evaluated)
                    precondition(zip(plain, weighed).allSatisfy { a, b in a.map { b?.agrees(with: $0) == true } ?? (b == nil) },
                                 "routes weighed side by side differ")
                }
                return weighed
            }

            // Candidates from anchor to anchor (through the owner's positions only).
            let base = [0] + hardSlots + [lastSlot]
            var candidates: [Evaluation] = [], seen = Set<[RoadRouter.Navigator.EdgeKey]>()
            func offer(_ route: RoadRouter.Navigator.Route?) -> Bool {
                guard let route, seen.insert(route.edgeKeys).inserted, let evaluation = evaluated(route) else { return false }
                candidates.append(evaluation); return true
            }
            // Each objective's route, as `offer` takes them one after the other: a route already seen is
            // passed over before it is weighed, and one that cannot be weighed is still seen.
            let fresh = try navigateEach(base).compactMap { $0 }.filter { seen.insert($0.edgeKeys).inserted }
            for case let evaluation? in evaluatedEach(fresh) { candidates.append(evaluation) }
            guard !candidates.isEmpty else { return (failed(limitReached ? .searchLimit : .disconnected), []) }
            while candidates.count < parameters.candidateCount, !limitReached {
                var penalties: [RoadRouter.Navigator.EdgeKey: Double] = [:]
                for candidate in candidates { for key in candidate.route.edgeKeys { penalties[key] = parameters.alternativePenalty } }
                guard offer(try navigate(base, objectives[0], penalties: penalties)) else { break }
            }
            var scored = candidates.count
            func ordered(_ a: Evaluation, _ b: Evaluation) -> Bool {
                a.route.edgeKeys.lexicographicallyPrecedes(b.route.edgeKeys, by: { ($0.wayID, $0.from, $0.to) < ($1.wayID, $1.from, $1.to) })
            }
            func better(_ a: Evaluation, _ b: Evaluation) -> Bool { a.score == b.score ? ordered(a, b) : a.score < b.score }
            guard var best = candidates.min(by: better) else { return (failed(.disconnected), []) }

            let slotOfVoter = Dictionary(uniqueKeysWithValues: attached.enumerated().map { ($0.element, $0.offset + 1) })
            // A photo far from the route that was thinned away cannot become a via point: ask for it.
            let wanted = voters.indices.filter { best.excess[$0] > parameters.viaAgreeMeters && slotOfVoter[$0] == nil }
                .sorted { (best.excess[$0], -$0) > (best.excess[$1], -$1) }
            if !wanted.isEmpty, forced.isEmpty { return (failed(.photosDisagree), Array(wanted.prefix(32))) }

            // Via points, on strong disagreement only. A via point is kept by what the photos hold against
            // the route, counted photo by photo: one good photo is not outvoted by the number of the others.
            var vias: [Int] = [], refused = Set<Int>()
            func lighter(_ a: Evaluation, _ b: Evaluation) -> Bool { a.burden == b.burden ? better(a, b) : a.burden < b.burden }
            // The routes through the via points the loop picks next while each is refused, searched side by
            // side with the one it picks now. A refusal leaves the route and the via points as they were,
            // so the next pick is the next eligible photo and its waypoints are known now. Kept by their
            // waypoints, let go of once a via point is taken; one not reached is never looked at.
            var searchedAhead: [[Int]: (routes: [RoadRouter.Navigator.Route?], limited: Bool)] = [:]
            let picksAhead = max(1, min(4, RoutingTuning.workers / objectives.count))
            while vias.count < parameters.maximumViaPoints, !limitReached {
                try checkStop()
                let far = voters.indices.filter { best.excess[$0] > parameters.viaAgreeMeters }
                let strong = far.contains { best.excess[$0] > parameters.viaStrongMeters }
                guard strong || far.count >= 2 else { break }
                let eligible = far.filter { voter in
                    guard let slot = slotOfVoter[voter] else { return false }
                    guard !refused.contains(voter), !vias.contains(voter), !hardVoters.contains(voter), let road = nearestRoad[voter] else { return false }
                    return !choices(slot).isEmpty && (road <= parameters.viaSnapMeters || best.excess[voter] >= 10 * road)
                }
                guard let pick = eligible.max(by: { (best.excess[$0], -$0) < (best.excess[$1], -$1) }) else { break }
                func waypoints(_ pick: Int) -> [Int] { [0] + (vias + [pick] + hardVoters).sorted().compactMap { slotOfVoter[$0] } + [lastSlot] }
                let through = waypoints(pick)
                let routes: [RoadRouter.Navigator.Route?]
                if let early = searchedAhead.removeValue(forKey: through) {
                    routes = early.routes
                    if early.limited { limitReached = true }
                    if RoutingTuning.verifies {
                        let plain = try navigateEach(several: [through])[0]!
                        precondition(plain.limited == early.limited && plain.routes.map { $0?.edgeKeys } == early.routes.map { $0?.edgeKeys }
                            && plain.routes.map { $0?.cost } == early.routes.map { $0?.cost }, "via route searched ahead differs")
                    }
                } else if objectives.count * picksAhead > 1 {
                    // This pick, then the ones refusals would lead to, in the order the loop takes them.
                    let next = eligible.filter { $0 != pick }.sorted { (best.excess[$0], -$0) > (best.excess[$1], -$1) }.prefix(picksAhead - 1)
                    let lists = [through] + next.map(waypoints)
                    let found = try navigateEach(several: lists)
                    for (list, result) in zip(lists, found).dropFirst() { searchedAhead[list] = result }
                    routes = found[0]!.routes
                    if found[0]!.limited { limitReached = true }
                } else {
                    routes = try navigateEach(through)
                }
                let trials = evaluatedEach(routes.compactMap { $0 }).compactMap { $0 }
                scored += trials.count
                let agreeing = far.contains { other in
                    other != pick && hypot(voters[other].xy.x - voters[pick].xy.x, voters[other].xy.y - voters[pick].xy.y) <= parameters.viaAgreeMeters
                }
                let allowed = (parameters.viaDetourFactor * best.excess[pick] + parameters.viaDetourSlackMeters)
                    * (agreeing ? parameters.viaAgreeingDetourMultiple : 1)
                // The detour must reach the photo, be one the mode can travel in the time between the
                // photos either side, and leave the others no worse off.
                if let trial = trials.filter({ $0.route.meters - best.route.meters <= allowed && $0.excess[pick] <= parameters.viaAgreeMeters }).min(by: lighter),
                   trial.burden < best.burden, trial.impossibleLegs <= best.impossibleLegs,
                   trial.wrinkledLegs(through: Set(vias + [pick]), parameters).count <= best.wrinkledLegs(through: Set(vias), parameters).count,
                   trial.fitsRecordedTime || !best.fitsRecordedTime {
                    // With this one in place, a photo refused before may fit: the route between them has changed.
                    best = trial; vias.append(pick); refused.removeAll(); searchedAhead.removeAll()
                    // Refused before, reached now: the route this attempt ends with passes it.
                    unreachable.remove(between[pick].id)
                } else {
                    refused.insert(pick)
                    // Every road that reaches the photo misses the recorded time, while the road past it fits.
                    let reaching = trials.filter { $0.route.meters - best.route.meters <= allowed && $0.excess[pick] <= parameters.viaAgreeMeters }
                    if mayFindUnreachable, journey.lonePositions.contains(between[pick].id), best.fitsRecordedTime, best.impossibleLegs == 0,
                       !reaching.isEmpty, reaching.allSatisfy({ !$0.fitsRecordedTime || $0.impossibleLegs > best.impossibleLegs }) {
                        unreachable.insert(between[pick].id)
                    }
                }
            }

            let viaIDs = vias.sorted().map { between[$0].id }
            var summary = best.summary(viaIDs: viaIDs, photoOrder: photoOrder, parameters: parameters)
            summary.startGapMeters = best.geometry.first.map { GeoMath.distance(first.coordinate, $0) } ?? 0
            summary.endGapMeters = best.geometry.last.map { GeoMath.distance(last.coordinate, $0) } ?? 0
            summary.meanResidualMeters = (summary.startGapMeters + summary.endGapMeters
                + best.residuals.reduce(0) { $0 + min($1, parameters.residualCapMeters) }) / Double(voters.count + 2)
            func rejected(_ failure: RouteFirstResult.Failure, leg: (Int?, Int?)? = nil, shape: Bool = false) -> (RouteFirstResult, [Int]) {
                var result = failed(failure, summary, scored: scored)
                if let leg { result.brokenLeg = (leg.0.map { between[$0].id } ?? first.id, leg.1.map { between[$0].id } ?? last.id) }
                result.refusedForShape = shape || failure == .wrinkle
                return (result, [])
            }
            // An anchor may be put on a road farther than its nearest one only so far: beyond that the
            // roads that do connect are somewhere the traveller was not.
            for (slot, node) in [(0, best.route.chosen.first), (lastSlot, best.route.chosen.last)] {
                guard let node, let chosen = choices(slot)[node], let nearest = attachment.snaps[slot].map(\.distanceMeters).min() else { continue }
                if chosen - nearest > parameters.anchorExcessMeters { return rejected(.disconnected) }
            }
            // A road cannot be much shorter than the straight line between its ends: when it is, both
            // anchors were put on one stretch of road away from where they were recorded.
            let apart = GeoMath.distance(first.coordinate, last.coordinate)
            if apart > parameters.nearbyMeters, summary.distanceMeters < 0.5 * apart { return rejected(.noNetworkNearAnchor) }
            // One stretch between two placed photos that the mode cannot cover in their time, or that is a
            // wrinkle for the line between them, fails the route and is named: the caller can keep the rest.
            if parameters.rejectsImpossibleLegs, best.impossibleLegs > 0 { return rejected(.infeasibleTime, leg: best.impossibleLeg) }
            if parameters.rejectsWrinkledLegs, let leg = best.wrinkledLegs(through: Set(vias), parameters).first { return rejected(.wrinkle, leg: leg) }
            guard best.fitsRecordedTime else { return rejected(.infeasibleTime) }
            if !voters.isEmpty {
                // The photos must be on the route, not merely not against it. One standing on a road of
                // its own that the route never reaches names the stretch at fault: between the placed
                // photos either side of it. So does one the route misses by more than `maximumMissMeters`
                // with no road beside it: the roads at hand do not hold the way the traveller went.
                if parameters.rejectsUnreachedPhotos, let unreached = voters.indices.first(where: { voter in
                    guard !hardVoters.contains(voter) else { return false }
                    return best.residuals[voter] > parameters.maximumMissMeters
                        || (best.excess[voter] > parameters.viaStrongMeters && (nearestRoad[voter] ?? .infinity) <= parameters.viaSnapMeters)
                }) {
                    let placed = best.legStops.compactMap(\.voter)
                    return rejected(.photosDisagree, leg: (placed.last { $0 < unreached }, placed.first { $0 > unreached }))
                }
                // Too many far from it, or too few on it.
                if Double(summary.outliers) > parameters.maximumOutlierFraction * Double(voters.count) { return rejected(.photosDisagree) }
                if Double(summary.supporters) < parameters.minimumSupportFraction * Double(voters.count) { return rejected(.photosDisagree) }
            }
            if parameters.isWrinkle(summary.distanceMeters, over: photoOrder, ratio: parameters.wrinkleRatio) { return rejected(.wrinkle) }
            // Two ends and nothing between is the network's guess: taken on trust only over a short way,
            // and only while it is not long for the line between them.
            if summary.supporters == 0 {
                if summary.distanceMeters > parameters.maximumUnsupportedMeters { return rejected(.noEvidence) }
                if parameters.isWrinkle(summary.distanceMeters, over: photoOrder, ratio: parameters.unsupportedWrinkleRatio) { return rejected(.noEvidence, shape: true) }
            }
            // A short road whose only support is at its ends (a photo beside an end is that end again)
            // and which pivots where no photo is: the network's guess round a fork, not a way anyone was seen on.
            if parameters.refusesUnconfirmedPivots {
                let confirming = voters.indices.contains { voter in
                    best.placedAlong[voter] != nil && [first.coordinate, last.coordinate].allSatisfy {
                        GeoMath.distance(voters[voter].point.coordinate, $0) > parameters.pivotClearMeters
                    }
                }
                if !confirming, RouteFirstRoads.pivots(best.geometry, photos: firm.map(\.coordinate), parameters: parameters) {
                    var refused = rejected(.noEvidence, shape: true)
                    refused.0.pivots = true
                    return refused
                }
            }
            return (RouteFirstResult(journeyID: journey.id, mode: journey.mode, failure: nil, route: summary,
                placements: best.placements(journey: journey, viaIDs: Set(viaIDs), parameters: parameters), candidatesScored: scored), [])
        }

        // The ladders tried in turn: from where the journeys either side put both ends, then the start
        // alone, then neither; each ends at the first that is confident. Within a ladder a wider reach for
        // the anchors is tried only when the nearer roads lead nowhere. A rung is one reach of one ladder.
        var ladders: [(fixed: GeoCoordinate?, fixedLast: GeoCoordinate?)] = []
        if fixedStart != nil || fixedEnd != nil {
            ladders.append((fixedStart, fixedEnd))
            if fixedStart != nil, fixedEnd != nil { ladders.append((fixedStart, nil)) }
        }
        ladders.append((nil, nil))
        let radii = parameters.anchorSnapRadii
        let rungs = ladders.flatMap { ladder in radii.map { (fixed: ladder.fixed, fixedLast: ladder.fixedLast, radius: $0) } }
        /// One rung: the attempt at its reach, and again with the photos it asks for; with the lone
        /// positions its last attempt found unreachable.
        func climb(_ rung: Int, ahead: (abandoned: () -> Bool, searchCancelled: () -> Bool)? = nil) throws -> (result: RouteFirstResult, unreachable: Set<UUID>) {
            let (fixed, fixedLast, radius) = rungs[rung]
            var unreachable = Set<UUID>()
            var (result, wanted) = try attempt(radius, forced: [], fixed: fixed, fixedLast: fixedLast, unreachable: &unreachable, ahead: ahead)
            if !wanted.isEmpty {
                result = try attempt(radius, forced: Set(wanted), fixed: fixed, fixedLast: fixedLast, unreachable: &unreachable, ahead: ahead).result
            }
            return (result, unreachable)
        }
        /// What the ladders settle on, given each rung's result by `rung` in the order they are climbed,
        /// and the last rung climbed.
        func settled(_ rung: (Int) throws -> RouteFirstResult) throws -> (result: RouteFirstResult, last: Int?) {
            var last: Int?
            func ladder(_ number: Int) throws -> RouteFirstResult {
                var outcome = failed(.noNetworkNearAnchor)
                for step in radii.indices {
                    let result = try rung(number * radii.count + step)
                    last = number * radii.count + step
                    if result.failure != .noNetworkNearAnchor, result.failure != .disconnected { return result }
                    if !(outcome.failure == .disconnected && result.failure == .noNetworkNearAnchor) { outcome = result }
                }
                return outcome
            }
            for number in ladders.indices.dropLast() {
                let result = try ladder(number)
                if result.isConfident { return (result, last) }
            }
            return (try ladder(ladders.count - 1), last)
        }
        /// The ladders climbed one rung after another, as before.
        func climbedInTurn() throws -> (result: RouteFirstResult, unreachable: Set<UUID>) {
            var unreachable = Set<UUID>()
            let result = try settled { rung in
                let climbed = try climb(rung)
                unreachable = climbed.unreachable
                return climbed.result
            }.result
            return (result, unreachable)
        }
        /// Every rung climbed at once, ahead of need: the rungs are taken in order as the climb in turn
        /// would take them, up to the one it settles on, and the rungs after that are stopped and let go
        /// of with whatever they found or threw. An error is thrown only by a rung the climb in turn reaches.
        func climbedTogether() throws -> (result: RouteFirstResult, unreachable: Set<UUID>) {
            let board = RungBoard(count: rungs.count)
            /// Rung `index`'s result once it is known; a rung not yet known is climbed here, in turn.
            func known(_ index: Int) throws -> RouteFirstResult { try (board.outcome(index) ?? Result { try climb(index) }).get().result }
            /// Rung `index`'s result, or `Pending` while it is still being climbed.
            func found(_ index: Int) throws -> RouteFirstResult {
                guard let outcome = board.outcome(index) else { throw RungBoard.Pending() }
                return try outcome.get().result
            }
            withUnsafeCurrentTask { task in
                // A rung the climb in turn reaches is never abandoned (the board is settled only once it is
                // known), so it looks at the task's cancellation only where it did on the task's thread:
                // in its splices and its searches.
                let ahead = (abandoned: { board.decided.isSet }, searchCancelled: { (task?.isCancelled ?? false) || board.decided.isSet })
                _ = try? ParallelWork.orderedMap(Array(rungs.indices), width: min(width, rungs.count), observesTask: false) { index in
                    guard !board.decided.isSet else { return }
                    board.put(Result { try climb(index, ahead: ahead) }, at: index)
                    // Settled once every rung the climb in turn would reach is known.
                    do { _ = try settled(found); board.decided.set() }
                    catch is RungBoard.Pending {}
                    catch { board.decided.set() }
                }
            }
            let (result, last) = try settled(known)
            return (result, try last.map { last in try (board.outcome(last) ?? Result { try climb(last) }).get().unreachable } ?? [])
        }
        let result: RouteFirstResult
        if width > 1, rungs.count > 1 {
            (result, unreachable) = try climbedTogether()
            // A task cancelled while the climbs ran stops either where it may: nothing to compare.
            if RoutingTuning.verifies, !Task.isCancelled {
                do {
                    let plain = try climbedInTurn()
                    precondition(Task.isCancelled || (plain.result.agrees(with: result) && plain.unreachable == unreachable),
                                 "anchor reaches climbed together differ")
                } catch is CancellationError where Task.isCancelled {}
            }
        } else {
            (result, unreachable) = try climbedInTurn()
        }
        // The photos disagree only because one device's lone reading (or burst) cannot be reached in its
        // time: that reading is wrong, not the route. Set it aside with the rest of its burst, place it by
        // its time, and keep the route of a second matching only when it is confident.
        guard mayFindUnreachable, result.failure == .photosDisagree, let pick = journey.points.first(where: { unreachable.contains($0.id) })?.id,
              let aside = burst(of: pick, in: journey, parameters: parameters), unreachable.isSubset(of: aside) else { return result }
        let again = try match(journey.settingAside(aside, as: .unreachable), prepared: given, parameters: parameters,
            fixedStart: fixedStart, fixedEnd: fixedEnd, settingAside: false, width: width)
        return again.isConfident ? again : result
    }

    /// The rungs of the anchor ladders climbed at once: each rung's outcome once known, and whether the
    /// climb in turn has been settled (the rungs after it then stop). Only reached through its lock.
    final class RungBoard: @unchecked Sendable {
        struct Pending: Error {}
        let decided = CancelFlag()
        private let lock = NSLock()
        private var outcomes: [Result<(result: RouteFirstResult, unreachable: Set<UUID>), Error>?]
        init(count: Int) { outcomes = Array(repeating: nil, count: count) }
        func put(_ outcome: Result<(result: RouteFirstResult, unreachable: Set<UUID>), Error>, at index: Int) {
            lock.lock(); outcomes[index] = outcome; lock.unlock()
        }
        func outcome(_ index: Int) -> Result<(result: RouteFirstResult, unreachable: Set<UUID>), Error>? {
            lock.lock(); defer { lock.unlock() }; return outcomes[index]
        }
    }

    /// A lone position with the rest of its burst: the same device's photos within `witnessMeters` and
    /// `witnessSeconds` of it, the firm ones and those already set aside as repeats of it. All of them
    /// are put where their time falls and shown there. Nil when the burst reaches an anchor.
    static func burst(of id: UUID, in journey: RouteFirstJourney, parameters: RouteFirstParameters) -> Set<UUID>? {
        guard let point = journey.points.first(where: { $0.id == id }) else { return nil }
        func near(_ other: TrackObservation) -> Bool {
            abs(other.timestamp.timeIntervalSince(point.timestamp)) <= parameters.witnessSeconds
                && GeoMath.distance(other.coordinate, point.coordinate) <= parameters.witnessMeters
        }
        guard !near(journey.start.observation), !near(journey.end.observation) else { return nil }
        // Every other position near it is the same device's photo (`lonePositions`): its burst.
        return Set(journey.points.filter { $0.id == id || (near($0) && (journey.lonePositions.contains($0.id)
            || journey.weak[$0.id].map { $0.isStaleFix || $0 == .broad } == true)) }.map(\.id))
    }

    /// One candidate route and what the photos say about it.
    struct Evaluation {
        let route: RoadRouter.Navigator.Route
        let geometry: [GeoCoordinate]
        let xy: [RouteFirstPlane.Point]
        let cumulative: [Double]
        let cumulativeSeconds: [Double]
        /// Per voter: distance to the route at its place in time order, and that place along the route.
        var residuals: [Double] = []
        /// The residual less the voter's distance from any road: what the route itself is missed by.
        var excess: [Double] = []
        var along: [Double?] = []
        var outOfOrder = 0
        var lateLegs = 0
        var fitsRecordedTime = true
        var score = 0.0
        /// Where each voter is placed on the route: in order and near enough, or a position the owner set.
        var placedAlong: [Double?] = []
        /// Stretches between two placed photos longer than the mode covers in the time between them, and
        /// stretches far longer than the line between the two photos; with the first of each (voter
        /// indexes, nil for an anchor).
        var impossibleLegs = 0
        var impossibleLeg: (Int?, Int?)?
        /// The anchors and the placed voters in order: time from the start, metres along, voter index.
        var legStops: [(time: Double, along: Double, voter: Int?, at: GeoCoordinate)] = []
        /// What the photos hold against the route, photo by photo (not averaged).
        var burden = 0.0
        let voterIDs: [UUID]

        init?(route: RoadRouter.Navigator.Route, navigator: RoadRouter.Navigator, plane: RouteFirstPlane,
              voters: [(point: TrackObservation, xy: RouteFirstPlane.Point)], allowance: [Double], journey: RouteFirstJourney,
              parameters: RouteFirstParameters, width: Int = RoutingTuning.workers) {
            let coordinates = route.nodeIDs.compactMap(navigator.coordinate)
            guard coordinates.count == route.nodeIDs.count, !coordinates.isEmpty else { return nil }
            self.route = route
            geometry = coordinates
            xy = coordinates.map(plane.point)
            var meters = [0.0], time = [0.0]
            for index in route.edgeMeters.indices {
                meters.append(meters[index] + route.edgeMeters[index])
                time.append(time[index] + route.edgeSeconds[index] / (journey.mode == .driving ? parameters.speedTolerance : 1))
            }
            cumulative = meters; cumulativeSeconds = time
            voterIDs = voters.map(\.point.id)

            // Each voter's places on the route: the nearest point of every stretch that passes within reach.
            let scanned = Self.places(of: voters.map(\.xy), on: xy, meters: meters, edgeMeters: route.edgeMeters,
                                      reach: parameters.residualCapMeters, width: width)
            let places = scanned.map(\.places), nearest = scanned.map(\.nearest)
            // Order-keeping choice: least total distance, going back along the route costs the metres gone back.
            var costs: [[Double]] = [], back: [[Int]] = [], previous: Int?
            for index in voters.indices {
                guard !places[index].isEmpty else { costs.append([]); back.append([]); continue }
                var row: [Double] = [], from: [Int] = []
                for place in places[index] {
                    guard let previous else { row.append(place.distance); from.append(-1); continue }
                    var least = Double.infinity, source = -1
                    for (choice, earlier) in places[previous].enumerated() {
                        let gone = max(0, earlier.along - place.along - parameters.monotoneToleranceMeters)
                        let cost = costs[previous][choice] + gone
                        if cost < least { least = cost; source = choice }
                    }
                    row.append(least + place.distance); from.append(source)
                }
                costs.append(row); back.append(from); previous = index
            }
            var chosen: [Int?] = Array(repeating: nil, count: voters.count)
            if let last = previous {
                var choice = costs[last].indices.min { costs[last][$0] < costs[last][$1] } ?? 0
                var index = last
                while true {
                    chosen[index] = choice
                    let source = back[index][choice]
                    guard source >= 0, let earlier = (0..<index).last(where: { !places[$0].isEmpty }) else { break }
                    choice = source; index = earlier
                }
            }
            var furthest = 0.0
            for index in voters.indices {
                if let choice = chosen[index] {
                    let place = places[index][choice]
                    residuals.append(place.distance); along.append(place.along)
                    if place.along < furthest - parameters.monotoneToleranceMeters { outOfOrder += 1 }
                    furthest = max(furthest, place.along)
                } else { residuals.append(nearest[index]); along.append(nil) }
            }

            excess = residuals.indices.map { max(0, residuals[$0] - allowance[$0]) }
            // Lag-aware time check: each position may be `lagSeconds` older than its timestamp.
            func seconds(at alongMeters: Double) -> Double {
                guard let upper = cumulative.firstIndex(where: { $0 >= alongMeters }), upper > 0 else { return 0 }
                let span = cumulative[upper] - cumulative[upper - 1]
                let fraction = span > 0 ? (alongMeters - cumulative[upper - 1]) / span : 0
                return cumulativeSeconds[upper - 1] + fraction * (cumulativeSeconds[upper] - cumulativeSeconds[upper - 1])
            }
            let start = journey.start.observation.timestamp, lag = parameters.lagSeconds
            var stops: [(time: Double, along: Double)] = [(0, 0)]
            for index in voters.indices {
                if let place = along[index], place >= stops[stops.count - 1].along {
                    stops.append((voters[index].point.timestamp.timeIntervalSince(start), place))
                }
            }
            stops.append((journey.elapsedSeconds, meters[meters.count - 1]))
            var earliest = -lag
            for (a, b) in zip(stops, stops.dropFirst()) {
                let arrival = earliest + seconds(at: b.along) - seconds(at: a.along)
                if arrival > b.time { lateLegs += 1; earliest = b.time - lag } else { earliest = max(b.time - lag, arrival) }
            }
            fitsRecordedTime = time[time.count - 1] <= journey.elapsedSeconds + lag
            // Placement, and the hard time check between placed photos at the mode's ceiling.
            var reached = 0.0
            var placedStops: [(time: Double, along: Double, voter: Int?, at: GeoCoordinate)] = [(0, 0, nil, journey.start.observation.coordinate)]
            for index in voters.indices {
                let owners = journey.hardViaIDs.contains(voters[index].point.id)
                if let place = along[index], place >= reached - parameters.monotoneToleranceMeters,
                   owners || residuals[index] <= parameters.maximumPlacementMeters {
                    reached = max(place, reached)
                    placedAlong.append(reached)
                    placedStops.append((voters[index].point.timestamp.timeIntervalSince(start), reached, index, voters[index].point.coordinate))
                } else { placedAlong.append(nil) }
            }
            placedStops.append((journey.elapsedSeconds, meters[meters.count - 1], nil, journey.end.observation.coordinate))
            for (a, b) in zip(placedStops, placedStops.dropFirst()) {
                let travelled = b.along - a.along
                if travelled > journey.mode.ceilingMetersPerSecond * (b.time - a.time + parameters.legSlackSeconds) + parameters.legSlackMeters {
                    impossibleLegs += 1
                    if impossibleLeg == nil { impossibleLeg = (a.voter, b.voter) }
                }
            }
            legStops = placedStops
            burden = parameters.residualWeight * excess.reduce(0) { $0 + min($1, parameters.residualCapMeters) } / parameters.residualScaleMeters
                + parameters.monotoneWeight * Double(outOfOrder) + parameters.lateWeight * Double(lateLegs)
            let legs = Double(stops.count - 1)
            let residual = voters.isEmpty ? 0 : excess.reduce(0) { $0 + min($1, parameters.residualCapMeters) }
                / parameters.residualScaleMeters / Double(voters.count)
            let order = voters.isEmpty ? 0 : Double(outOfOrder) / Double(voters.count)
            let late = Double(lateLegs) / max(1, legs)
            let length = min(3, time[time.count - 1] / max(1, journey.elapsedSeconds))
            let firm = [journey.start.observation.coordinate] + voters.map(\.point.coordinate) + [journey.end.observation.coordinate]
            let photoOrder = zip(firm, firm.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) }
            let distance = min(5, meters[meters.count - 1] / max(100, photoOrder))
            // A car keeps to the faster road: a shorter way through villages wins only where photos place it
            // there (residual), never for its length alone.
            let distanceWeight = journey.mode == .driving ? 0 : parameters.distanceWeight
            score = parameters.residualWeight * residual + parameters.monotoneWeight * order + parameters.lateWeight * late
                + parameters.lengthWeight * length + distanceWeight * distance + (fitsRecordedTime ? 0 : 10)
        }

        struct Place: Equatable { let along: Double; let distance: Double }

        /// The same route, and the same said of it by every photo (for the self-checks).
        func agrees(with other: Evaluation) -> Bool {
            route.edgeKeys == other.route.edgeKeys && route.cost == other.route.cost && geometry == other.geometry
                && residuals == other.residuals && excess == other.excess && along == other.along && placedAlong == other.placedAlong
                && outOfOrder == other.outOfOrder && lateLegs == other.lateLegs && fitsRecordedTime == other.fitsRecordedTime
                && impossibleLegs == other.impossibleLegs && score == other.score && burden == other.burden
                && legStops.map(\.along) == other.legStops.map(\.along) && legStops.map(\.voter) == other.legStops.map(\.voter)
        }

        /// Below this many voter-and-segment pairs the scan stays on the calling thread: handing the
        /// voters out would cost more than it saves.
        static let parallelScanPairs = 20_000

        /// Each voter's places on the route (the nearest point of every run of segments within `reach`, in
        /// order along it) and its least distance from the route. A voter reads only the route, so the
        /// voters are scanned on up to `width` threads and put back in their order; `width` 1, or a small
        /// scan, is the plain loop. The self-check scans them one at a time again and compares.
        static func places(of voters: [RouteFirstPlane.Point], on xy: [RouteFirstPlane.Point], meters: [Double], edgeMeters: [Double],
                           reach: Double, width: Int) -> [(places: [Place], nearest: Double)] {
            func scan(_ voter: RouteFirstPlane.Point) -> (places: [Place], nearest: Double) {
                var found: [Place] = [], run: Place?, least = Double.infinity
                for segment in 0..<max(0, xy.count - 1) {
                    let a = xy[segment], b = xy[segment + 1]
                    let dx = b.x - a.x, dy = b.y - a.y, squared = dx * dx + dy * dy
                    let t = squared > 0 ? max(0, min(1, ((voter.x - a.x) * dx + (voter.y - a.y) * dy) / squared)) : 0
                    let distance = hypot(voter.x - (a.x + t * dx), voter.y - (a.y + t * dy))
                    least = min(least, distance)
                    if distance <= reach {
                        let place = Place(along: meters[segment] + t * edgeMeters[segment], distance: distance)
                        if run.map({ place.distance < $0.distance }) ?? true { run = place }
                    } else if let finished = run { found.append(finished); run = nil }
                }
                if let run { found.append(run) }
                if xy.count == 1 { least = hypot(voter.x - xy[0].x, voter.y - xy[0].y) }
                return (found, least)
            }
            guard width > 1, voters.count > 1, voters.count * xy.count >= parallelScanPairs,
                  let scanned = try? ParallelWork.orderedMap(voters, width: width, observesTask: false, scan) else { return voters.map(scan) }
            if RoutingTuning.verifies {
                let plain = voters.map(scan)
                precondition(plain.map(\.places) == scanned.map(\.places) && plain.map(\.nearest) == scanned.map(\.nearest),
                             "voters scanned in parallel differ")
            }
            return scanned
        }

        /// Stretches between two placed photos far longer than the line between them. One that begins or
        /// ends at a via point is not held against the route: that photo is why the road goes there, and
        /// the detour bound has already limited how far. A stretch keeps the whole `wrinkleExcessMeters`
        /// however short its line: photos at both its ends confirm the route around it, and a shorter
        /// excess for a short line splits confirmed journeys apart and leaves many photos unplaced for a
        /// few spikes removed.
        func wrinkledLegs(through vias: Set<Int>, _ parameters: RouteFirstParameters) -> [(Int?, Int?)] {
            zip(legStops, legStops.dropFirst()).compactMap { a, b in
                if let voter = a.voter, vias.contains(voter) { return nil }
                if let voter = b.voter, vias.contains(voter) { return nil }
                let travelled = b.along - a.along, line = GeoMath.distance(a.at, b.at)
                return travelled > parameters.wrinkleRatio * line && travelled - line > parameters.wrinkleExcessMeters ? (a.voter, b.voter) : nil
            }
        }

        func summary(viaIDs: [UUID], photoOrder: Double, parameters: RouteFirstParameters) -> RouteFirstResult.Route {
            RouteFirstResult.Route(geometry: geometry, wayIDs: route.wayIDs, cumulativeMeters: cumulative, distanceMeters: cumulative[cumulative.count - 1],
                minimumSeconds: route.seconds, viaObservationIDs: viaIDs, score: score, voters: residuals.count,
                outliers: excess.filter { $0 > parameters.outlierMeters }.count, outOfOrder: outOfOrder, lateLegs: lateLegs,
                photoOrderMeters: photoOrder, supporters: placedAlong.compactMap { $0 }.count, impossibleLegs: impossibleLegs,
                longestUnsupportedMeters: zip(legStops, legStops.dropFirst()).map { $1.along - $0.along }.max() ?? cumulative[cumulative.count - 1],
                cumulativeSeconds: cumulativeSeconds)
        }

        func coordinate(at alongMeters: Double) -> GeoCoordinate? {
            guard let upper = cumulative.firstIndex(where: { $0 >= alongMeters }) else { return geometry.last }
            guard upper > 0 else { return geometry.first }
            let span = cumulative[upper] - cumulative[upper - 1]
            guard span > 0 else { return geometry[upper] }
            return GeoMath.interpolate(geometry[upper - 1], geometry[upper], fraction: max(0, min(1, (alongMeters - cumulative[upper - 1]) / span)))
        }

        /// Every position of the journey on the route, in time order along it.
        func placements(journey: RouteFirstJourney, viaIDs: Set<UUID>, parameters: RouteFirstParameters) -> [RouteFirstPlacement] {
            let total = cumulative[cumulative.count - 1]
            let voterIndex = Dictionary(voterIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            func placement(_ point: TrackObservation, along: Double?, basis: RouteFirstPlacement.Basis) -> RouteFirstPlacement {
                let placed = along.flatMap(coordinate(at:))
                return RouteFirstPlacement(observationID: point.id, recorded: point.coordinate, placed: placed, alongMeters: placed == nil ? nil : along,
                    cutMeters: placed == nil ? nil : along, movedMeters: placed.map { GeoMath.distance(point.coordinate, $0) },
                    basis: placed == nil ? .unplaced : basis, weakRule: journey.weak[point.id])
            }
            // Firm positions first: they fix the scale the others are timed against.
            var firmPlaced: [(time: Date, along: Double)] = [(journey.start.observation.timestamp, 0)]
            var result: [UUID: RouteFirstPlacement] = [:]
            /// An anchor is put on the route's end only within the reach any firm photo is moved by. Farther
            /// off it stays where it was recorded, and the route's end is where the journey is cut.
            func anchor(_ point: TrackObservation, along: Double) -> RouteFirstPlacement {
                let onRoute = placement(point, along: along, basis: .anchor)
                guard (onRoute.movedMeters ?? .infinity) > parameters.maximumPlacementMeters else { return onRoute }
                var kept = placement(point, along: nil, basis: .unplaced)
                kept.cutMeters = along
                return kept
            }
            result[journey.start.observation.id] = anchor(journey.start.observation, along: 0)
            for point in journey.points where journey.weak[point.id] == nil {
                guard point.id != journey.start.observation.id, point.id != journey.end.observation.id, let index = voterIndex[point.id] else { continue }
                if let kept = placedAlong[index] {
                    let owners = journey.hardViaIDs.contains(point.id)
                    result[point.id] = placement(point, along: kept, basis: owners ? .ownerVia : (viaIDs.contains(point.id) ? .via : .projected))
                    firmPlaced.append((point.timestamp, kept))
                } else { result[point.id] = placement(point, along: nil, basis: .unplaced) }
            }
            result[journey.end.observation.id] = anchor(journey.end.observation, along: total)
            firmPlaced.append((journey.end.observation.timestamp, total))
            /// Where a time falls between the placed photos either side of it.
            func timed(_ time: Date) -> Double? {
                guard let after = firmPlaced.firstIndex(where: { $0.time >= time }) else { return nil }
                guard after > 0 else { return firmPlaced[0].along }
                let a = firmPlaced[after - 1], b = firmPlaced[after]
                let span = b.time.timeIntervalSince(a.time)
                return a.along + (span > 0 ? time.timeIntervalSince(a.time) / span : 0) * (b.along - a.along)
            }
            for point in journey.points {
                // Only a position known to be an earlier fix, or one no road reaches in its time, is put where
                // its time falls. An inferred or a broad one says nothing about the road and keeps its own place.
                if let rule = journey.weak[point.id], rule.isPlacedByTime, let place = timed(point.timestamp) {
                    let candidate = placement(point, along: place, basis: .timeInterpolated)
                    if (candidate.movedMeters ?? .infinity) <= parameters.maximumWeakPlacementMeters { result[point.id] = candidate; continue }
                }
                guard journey.weak[point.id] != nil || result[point.id]?.placed == nil else { continue }
                // Left where it was recorded; the route is still cut at its time.
                var unplaced = placement(point, along: nil, basis: .unplaced)
                unplaced.cutMeters = timed(point.timestamp)
                result[point.id] = unplaced
            }
            return journey.points.compactMap { result[$0.id] }
        }
    }
}
