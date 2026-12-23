import Foundation

/// The map legend's three lines, also drawn beside each move in the itinerary: what the move rests on.
public enum RecallHopLook: String, Sendable {
    case observed, inferred, unknown

    /// The line of several legs shown as one (a ride): the least certain of theirs, so the line never reads
    /// surer than a part of it. Nil for no legs.
    public static func weakest(_ looks: [RecallHopLook]) -> RecallHopLook? {
        func rank(_ look: RecallHopLook) -> Int {
            switch look {
            case .unknown: 0
            case .inferred: 1
            case .observed: 2
            }
        }
        return looks.min { rank($0) < rank($1) }
    }
}

extension RecallMapLayer {
    /// The mode a stored line stands for, as the map's marks read it; nil for a recorded track.
    public var travelMode: TravelMode? {
        if let manual = manualMode { return manual }
        if let road = roadMode { return road == .walking ? .walking : road == .cycling ? .cycling : .road }
        guard let raw = transportMode else { return nil }
        if raw == "flight" { return .flight }
        if let mode = TravelMode(rawValue: raw) { return mode }
        switch TransitMode(rawValue: raw) {
        case .ferry: return .ferry
        case .bus, .trolleybus: return .road
        case .unknown, nil: return nil
        default: return .rail
        }
    }
}

/// A route the owner drew, as the itinerary reads it: its time, the mode its legs agree on (unknown when
/// they do not, or for a leg no road joined), the least certain of its legs' lines and how far it runs.
/// Worked out once each time the map's lines change (`ArchiveStore.ownerRouteLines`), never per drawing.
public struct RecallDrawnRoute: Equatable, Sendable {
    public let routeID: UUID
    public let span: DateInterval
    public let mode: TravelMode
    public let look: RecallHopLook
    public let meters: Double

    public init(routeID: UUID, span: DateInterval, mode: TravelMode, look: RecallHopLook, meters: Double) {
        self.routeID = routeID; self.span = span; self.mode = mode; self.look = look; self.meters = meters
    }

    /// The routes the map's lines draw, one per route, earliest first, each over its legs' whole time.
    public static func lines(_ layers: [RecallMapLayer]) -> [RecallDrawnRoute] {
        var legs: [UUID: [RecallMapLayer]] = [:]
        for layer in layers { if let id = layer.ownerRouteID { legs[id, default: []].append(layer) } }
        return legs.compactMap { id, legs -> RecallDrawnRoute? in
            guard let start = legs.map(\.start).min(), let end = legs.map(\.end).max() else { return nil }
            // As `ArchiveStore.drawnHop` reads a leg: one no road joined is unconfirmed and says no mode.
            let read = legs.map { leg -> (mode: TravelMode, look: RecallHopLook) in
                leg.isUnconfirmedLink ? (.unknown, .unknown) : (leg.travelMode ?? .unknown, leg.kind == .unreviewedHypothesis ? .inferred : .observed)
            }
            let mode = read.allSatisfy { $0.mode == read[0].mode } ? read[0].mode : .unknown
            let meters = legs.reduce(0.0) { total, leg in
                total + zip(leg.geometry, leg.geometry.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) }
            }
            return RecallDrawnRoute(routeID: id, span: DateInterval(start: start, end: max(start, end)), mode: mode,
                                    look: RecallHopLook.weakest(read.map(\.look)) ?? .unknown, meters: meters)
        }
        .sorted { ($0.span.start, $0.routeID.uuidString) < ($1.span.start, $1.routeID.uuidString) }
    }

    /// The routes that need a line of their own on a day: those in its time that stand for none of its
    /// hops. A hop's line speaks for a route drawn over it (`RecallOwnerRouteCoverage.covers`, as
    /// `ArchiveStore.ownerRoute(covering:)` reads it); a route drawn where the app found no move has no
    /// other line in the itinerary.
    public static func unclaimed(_ routes: [RecallDrawnRoute], hops: [DateInterval], day: DateInterval) -> [RecallDrawnRoute] {
        routes.filter { route in
            route.span.start < day.end && route.span.end > day.start
                && !hops.contains { RecallOwnerRouteCoverage.covers(start: $0.start, end: $0.end, spans: [route.span]) }
        }
    }
}

/// Where a day's hops stand in its itinerary: each in front of the photo group it leads to, from the
/// group before. A hop that came from an earlier day stands in front of the group it reaches (the day's
/// first when it reaches none), and one from no group of this one in front of the day's first group; one that leaves the day's last group for a later day, or for no group, after
/// it, as does one to a later day that left an earlier group. A hop across midnight so has a line, and
/// its mode choices, on both of its days, never two on one.
public enum RecallHopPlacement {
    public struct Run<Hop> {
        /// The index of the group the run leaves from; nil in front of the day's first group.
        public let from: Int?
        /// Each hop in time order, with the group it itself leaves: the run's `from`, except for a hop that
        /// passed over groups of the day, which leaves an earlier one.
        public let placed: [(hop: Hop, from: Int?)]
        public var hops: [Hop] { placed.map(\.hop) }
        public init(from: Int?, hops: [Hop]) { self.from = from; placed = hops.map { ($0, from) } }
        public init(from: Int?, placed: [(hop: Hop, from: Int?)]) { self.from = from; self.placed = placed }
    }
    public struct Result<Hop> {
        public init() {}
        /// The hops in front of each group, by the group's index among the day's rows.
        public var before: [Int: Run<Hop>] = [:]
        /// The hops after the day's last group.
        public var after: Run<Hop>?
        public var all: [Hop] { before.sorted { $0.key < $1.key }.flatMap(\.value.hops) + (after?.hops ?? []) }
    }
    /// How far a hop may start before the group it leaves, or end after the group it reaches.
    public static let slack: TimeInterval = 300
    /// `groups`: the day's photo groups in time order, with their index among the day's rows. `spans`:
    /// the rows that are a block of the owner's, which can take in several of the app's groups and the
    /// hops between them; a hop that starts inside one comes right after it.
    public static func place<Hop>(_ hops: [Hop], groups: [(index: Int, start: Date, end: Date)], day: DateInterval, spans: Set<Int> = [],
                           id: (Hop) -> String, start: (Hop) -> Date, end: (Hop) -> Date) -> Result<Hop> {
        var result = Result<Hop>(), used = Set<String>()
        // The group a hop reaches: the first that has not ended before the hop does, with slack.
        func reaches(_ group: (index: Int, start: Date, end: Date), _ hop: Hop) -> Bool { group.end.addingTimeInterval(slack) >= end(hop) }
        func take(_ wanted: (Hop) -> Bool) -> [Hop] {
            let joined = hops.filter { !used.contains(id($0)) && wanted($0) }.sorted { start($0) < start($1) }
            used.formUnion(joined.map(id))
            return joined
        }
        var previous: (index: Int, start: Date, end: Date)?
        for group in groups {
            let arrives = group.start.addingTimeInterval(slack)
            let joined: [Hop]
            if let previous {
                let leaves = spans.contains(previous.index) ? previous.start : previous.end.addingTimeInterval(-slack)
                joined = take { start($0) >= leaves && start($0) < group.start && end($0) <= arrives }
            } else {
                // The day's first group: a hop from an earlier day that reaches it (it may end inside the
                // group, where its positions show the new place), or one from no group that ends at this one.
                joined = take { start($0) < group.start && end($0) > day.start
                    && (start($0) < day.start ? reaches(group, $0) : end($0) <= arrives) }
            }
            if !joined.isEmpty { result.before[group.index] = Run(from: previous?.index, hops: joined) }
            previous = group
        }
        // A hop from an earlier day that ends later in this one stands in front of the group it reaches, so
        // the photos taken on the way (aboard a night flight) come after its line; it leaves no group of the
        // day. One that reaches none (it ends after the day's last group, or on a later day) stays in front
        // of the day's first group.
        for hop in hops.sorted(by: { start($0) < start($1) }) where !used.contains(id(hop)) && start(hop) < day.start && end(hop) > day.start {
            guard let target = groups.first(where: { reaches($0, hop) }) ?? groups.first else { continue }
            used.insert(id(hop))
            let existing = result.before[target.index]
            result.before[target.index] = Run(from: existing?.from ?? nil, placed: ([(hop, nil)] + (existing?.placed ?? [])).sorted { start($0.hop) < start($1.hop) })
        }
        // A hop that spans a group of the day (the move's own positions passed that group's photos by: a
        // rough reading set aside), or ends inside a later group (photos placed from their neighbours joined
        // it), is no adjacent pair's: it stands in front of the group it reaches, the first after its start
        // that has not ended before it does, and names the group it left, so it never goes missing and the
        // rows read in time order. One that reaches no group is the day's last.
        // A hop made inside one group stays out of the rows, as it does between two adjacent ones.
        for hop in hops.sorted(by: { start($0) < start($1) }) where !used.contains(id(hop)) && start(hop) < day.end && end(hop) > day.start
            && !groups.contains(where: { $0.start <= start(hop) && end(hop) <= $0.end }) {
            guard let target = groups.first(where: { reaches($0, hop) && $0.start > start(hop) }) else { continue }
            used.insert(id(hop))
            // It leaves the group it left, even when it joins the run of hops that leave a later one.
            let left = groups.last { $0.start <= start(hop) && $0.index < target.index }
            if let existing = result.before[target.index] {
                result.before[target.index] = Run(from: existing.from, placed: (existing.placed + [(hop, left?.index)]).sorted { start($0.hop) < start($1.hop) })
            } else {
                result.before[target.index] = Run(from: left?.index, hops: [hop])
            }
        }
        if let last = previous {
            // Also a hop to a later day that left before the last group, which was taken on its way: it
            // names the group it left.
            let leaves = spans.contains(last.index) ? last.start : last.end.addingTimeInterval(-slack)
            let joined = take { start($0) < day.end && (start($0) >= leaves || end($0) > day.end) }
            func left(_ hop: Hop) -> Int { (start(hop) >= leaves ? last : groups.last { $0.start <= start(hop) } ?? last).index }
            if let first = joined.first { result.after = Run(from: left(first), placed: joined.map { ($0, left($0)) }) }
        }
        return result
    }
}

/// A hop between two photo groups: one the road directions draw, one they leave out, or a route the owner
/// drew where the app found no move (`RecallDrawnRoute.unclaimed`), which is no move of the analysis.
public enum RecallHop: Identifiable, Sendable {
    case planned(RecallOnlineRoadPlan.Request)
    /// `drawn`: the modes that, once saved, put the move on the map; `ends`: where it leaves and arrives.
    case open(MovementCandidate, meters: Double, drawn: Set<TravelMode>, ends: (departs: GeoCoordinate, arrives: GeoCoordinate)?)
    case drawn(RecallDrawnRoute)
    public var id: String {
        switch self {
        case .planned(let request): request.id
        case .open(let movement, _, _, _): "open:" + movement.id.uuidString
        case .drawn(let route): "drawn:" + route.routeID.uuidString
        }
    }
    public var start: Date {
        switch self { case .planned(let request): request.start; case .open(let movement, _, _, _): movement.start; case .drawn(let route): route.span.start }
    }
    public var end: Date {
        switch self { case .planned(let request): request.end; case .open(let movement, _, _, _): movement.end; case .drawn(let route): route.span.end }
    }
    /// The move of the analysis behind the hop; nil for a route the owner drew, which stands for none.
    public var movementID: UUID? {
        switch self { case .planned(let request): request.movementID; case .open(let movement, _, _, _): movement.id; case .drawn: nil }
    }
    /// Where the hop leaves and arrives, when known.
    public var ends: (departs: GeoCoordinate, arrives: GeoCoordinate)? {
        switch self {
        case .planned(let request): request.points.first.flatMap { first in request.points.last.map { (first.coordinate, $0.coordinate) } }
        case .open(_, _, _, let ends): ends
        case .drawn: nil
        }
    }
    /// The hop's line in the itinerary, for scrolling to it.
    public var rowKey: String { "hop:" + id }
    /// The plan's request for the hop; nil for a move the plan left out.
    public var request: RecallOnlineRoadPlan.Request? {
        if case .planned(let request) = self { return request }
        return nil
    }
    /// The route the owner drew, for a hop that is one.
    public var drawnRoute: RecallDrawnRoute? {
        if case .drawn(let route) = self { return route }
        return nil
    }
    /// The owner's saved choice for this hop is a review of the move (not a saved stage),
    /// so its history and revert live in the hop's own row.
    public var keepsModeInReview: Bool {
        switch self {
        case .planned(let request): request.stageID == nil
        case .open: true
        case .drawn: false
        }
    }
}


/// The hops a day's itinerary shows between its photo groups, worked out the same on every screen (the Mac
/// app's `RecallDayTimelineView.hopsBefore` and `openHops`).
public enum RecallDayHops {
    /// The modes a move the plan left out can be saved as (`RecallUnknownHopText.choices`).
    public static let choices: [TravelMode] = RecallUnknownHopText.choices

    /// The moves of `day` the plan left out (no request for them), that the owner did not dismiss and that are
    /// no partition's, which a mode once saved would put on the map: each an open hop with its ends and distance.
    public static func open(day: TripRecallDay, workspace: TripWorkspace, analysis: TripAnalysis, planned: Set<UUID>, partitioned: Set<UUID>,
                            reviews: [UUID: [TripReviewRevision]]) -> [RecallHop] {
        let candidates = analysis.movements.filter { movement in
            movement.pointIDs.count >= 2 && day.overlaps(start: movement.start, end: movement.end) && movement.end > movement.start &&
                !planned.contains(movement.id) && !partitioned.contains(movement.id) && reviews[movement.id]?.last?.decision != .dismissed
        }
        guard !candidates.isEmpty else { return [] }
        let wanted = Set(candidates.flatMap(\.pointIDs))
        let points = Dictionary(workspace.observations.lazy.filter { wanted.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return candidates.compactMap { movement in
            guard let first = points[movement.pointIDs[0]]?.coordinate, let last = points[movement.pointIDs[movement.pointIDs.count - 1]]?.coordinate else { return nil }
            let meters = GeoMath.distance(first, last)
            guard meters > 100 else { return nil }
            let drawn = RecallRoadRoutingPlan.drawnChoices(for: movement, points: movement.pointIDs.compactMap { points[$0] }, choices: choices)
            return drawn.isEmpty ? nil : .open(movement, meters: meters, drawn: drawn, ends: (first, last))
        }
    }

    /// Where the day's hops stand among its rows (`RecallHopPlacement.place`): the plan's requests, the moves
    /// it left out (`open`), and the owner's drawn routes no hop speaks for.
    /// - Parameters:
    ///   - planned: the plan's requests, when the plan is this analysis's (else every hop is an open one).
    ///   - open: the open hops, worked out with `open(...)` from the requests' moves (cached by the caller).
    ///   - ownerRoutes: the routes the owner drew (`RecallDrawnRoute.lines`).
    public static func before(rows: [RecallReadingRow], day: TripRecallDay, planned: [RecallOnlineRoadPlan.Request],
                              open: @autoclosure () -> [RecallHop], ownerRoutes: [RecallDrawnRoute]) -> RecallHopPlacement.Result<RecallHop> {
        // A group the owner moved here from another day stands outside the day's own time: no hop joins it.
        // Each run of photos is a group here, so the pieces of a group an owner's block cut each have
        // their hops; an owner's block that took in several groups also shows the hops made inside it.
        let groups = rows.enumerated().filter { $0.element.firstPhotoID != nil && day.contains($0.element.start) }
            .map { (index: $0.offset, start: $0.element.start, end: $0.element.end) }
        // A day with no photo group places no hop.
        guard let earliest = groups.lazy.map({ min($0.start, $0.end) }).min() else { return .init() }
        // Only the hops `place` can take: those that start before the day ends, and either end after it
        // starts or leave no earlier than the slack before one of its groups. The trip's other hops
        // would only be filtered out again once per group.
        let floor = earliest.addingTimeInterval(-RecallHopPlacement.slack), dayStart = day.interval.start, dayEnd = day.interval.end
        let moves = (planned.map(RecallHop.planned) + open())
            .filter { $0.start < dayEnd && ($0.end > dayStart || $0.start >= floor) }
        // A route the owner drew where no hop's line speaks for it (none found a move there) has a line of its own.
        let drawn = RecallDrawnRoute.unclaimed(ownerRoutes, hops: moves.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) },
                                               day: day.interval).map(RecallHop.drawn)
        let hops = moves + drawn
        let spans = Set(rows.indices.filter { rows[$0].events.first?.owner != nil })
        return RecallHopPlacement.place(hops, groups: groups, day: day.interval, spans: spans, id: \.id, start: \.start, end: \.end)
    }
}
