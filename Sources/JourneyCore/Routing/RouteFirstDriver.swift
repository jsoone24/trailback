import Foundation

/// Takes a trip's planned journeys through the matcher one at a time and keeps what came of each.
/// It is the whole procedure around `RouteFirstMatcher.match`, the same for the app's route
/// computation and for the replay that measures it:
///
/// - each journey is navigated over the areas offered for it, most detailed first, until one gives a
///   confident route, in its own mode and (when the speeds leave it open and its own mode finds no way
///   or stops short of an anchor) in its alternate, and `RouteFirstMatcher.preferred` keeps one;
/// - where the network is absent at an end, the part that has roads is navigated instead;
/// - a route that fails on one stretch between two photos is cut around that stretch, and a journey
///   with no route at all at its longest gap, so the rest can still be confident;
/// - a journey starts where the one before placed the photo they share, and when it cannot, the one
///   before is navigated again to end where this one begins.
///
/// Pure and deterministic: journeys are taken in a fixed order and nothing depends on the clock but
/// `matchSeconds`. `Source` names the roads a journey is navigated over (the app's stored areas).
public struct RouteFirstDriver<Source: Sendable>: Sendable {
    public struct Counters: Equatable, Sendable {
        public var plannedJourneys = 0
        /// Journeys with no route, cut at their longest gap.
        public var splitJourneys = 0
        /// Journeys cut around one stretch their route failed on.
        public var legSplitJourneys = 0
        /// Journeys cut back to the part that has roads.
        public var trimmedJourneys = 0
        /// Journeys no area was offered for.
        public var noNetworkJourneys = 0
        /// Journeys that began exactly where an earlier one placed the shared photo, and earlier
        /// journeys navigated again to end where the next one had to begin.
        public var sharedStarts = 0
        public var sharedEnds = 0
        /// Walks too fast to be walked all the way, taken as a walk, a ride and a walk.
        public var splitWalks = 0
        public var modes: [String: Int] = [:]
        public var matches = 0
        public var matchSeconds = 0.0
    }

    public let parameters: RouteFirstParameters
    public let splitsAtGaps: Bool
    /// Journeys as finally navigated (after trimming and cutting), in the order they were taken.
    public private(set) var journeys: [RouteFirstJourney] = []
    /// By journey id. A journey no area was offered for has none.
    public private(set) var results: [Int: RouteFirstResult] = [:]
    /// The roads each kept result was navigated over.
    public private(set) var sources: [Int: Source] = [:]
    public private(set) var counters = Counters()

    private var pending: [RouteFirstJourney]
    private var nextID: Int
    private var depth: [Int: Int] = [:]
    /// Where a confident journey put its two ends: a later journey that starts at one of them starts there.
    private var placedAnchors: [UUID: GeoCoordinate] = [:]
    /// The confident journey that ends at a photo, for navigating it again when the next cannot start there.
    private var endingAt: [UUID: (journey: RouteFirstJourney, source: Source)] = [:]

    public init(_ planned: [RouteFirstJourney], parameters: RouteFirstParameters = .init(), splitsAtGaps: Bool = true) {
        self.parameters = parameters
        self.splitsAtGaps = splitsAtGaps
        pending = planned.reversed()
        nextID = (planned.map(\.id).max() ?? -1) + 1
        counters.plannedJourneys = planned.count
    }

    public var isFinished: Bool { pending.isEmpty }
    /// The journeys still to take, the next first (a journey cut later adds its parts in front).
    public var upcoming: [RouteFirstJourney] { pending.reversed() }
    /// Journeys taken so far and still to take; the second grows when a journey is cut.
    public var progress: (done: Int, total: Int) { (journeys.count, journeys.count + pending.count) }

    /// Where an earlier journey placed this journey's start, as things stand: the fixed start it is
    /// navigated from when it is taken now.
    public func placedStart(of journey: RouteFirstJourney) -> GeoCoordinate? { placedAnchors[journey.start.observation.id] }

    /// Takes the next journey.
    /// - Parameters:
    ///   - offered: the roads to try for a journey in a mode, most detailed first.
    ///   - prepared: the index and graph of those roads for that mode (kept by the caller between
    ///     journeys); nil for roads that cannot be read, which are passed over.
    ///   - matchedAhead: a result the caller already worked out for this journey over these roads from
    ///     this fixed start (`RouteFirstMatcher.match` without a fixed end gives the same every time);
    ///     nil to match it here.
    public mutating func step(offered: (RouteFirstJourney, RouteFirstMode) throws -> [Source],
                              prepared: (Source, RouteFirstMode) throws -> RouteFirstMatcher.Prepared?,
                              matchedAhead: (RouteFirstJourney, Source, GeoCoordinate?) -> RouteFirstResult? = { _, _, _ in nil }) throws {
        guard let planned = pending.last else { return }
        try Task.checkCancellation()
        func match(_ journey: RouteFirstJourney, over source: Source, fixedStart: GeoCoordinate?, fixedEnd: GeoCoordinate? = nil,
                   counting counters: inout Counters) throws -> RouteFirstResult? {
            guard let roads = try prepared(source, journey.mode) else { return nil }
            let started = Date()
            defer { counters.matches += 1; counters.matchSeconds += Date().timeIntervalSince(started) }
            if fixedEnd == nil, let ahead = matchedAhead(journey, source, fixedStart) { return ahead }
            return try RouteFirstMatcher.match(journey, prepared: roads, parameters: parameters, fixedStart: fixedStart, fixedEnd: fixedEnd)
        }
        // Everything is worked out on copies and kept only at the end, so a step that throws (a
        // cancellation, an area that cannot be read) leaves the journey to be taken again.
        var counters = counters
        let fixed = placedAnchors[planned.start.observation.id]
        var byMode: [RouteFirstResult] = [], sourceOfMode: [RouteFirstMode: Source] = [:]
        for mode in [planned.mode] + (planned.alternateMode.map { [$0] } ?? []) {
            // The other mode is asked when the first finds no way at all, or when the photos are to choose.
            if mode != planned.mode, !RouteFirstMatcher.asksAlternate(after: byMode.first, comparing: planned.comparesModes,
                walked: planned.isPlannedWalk, parameters: parameters) { break }
            let journey = planned.travelled(by: mode)
            var best: RouteFirstResult?
            for source in try offered(journey, mode) {
                guard let result = try match(journey, over: source, fixedStart: fixed, counting: &counters) else { continue }
                if best == nil || (result.isConfident && !(best?.isConfident ?? false))
                    || (!(best?.isConfident ?? false) && best?.route == nil && result.route != nil) {
                    best = result; sourceOfMode[mode] = source
                }
                // The most detailed area that gives a confident route: stop there. So too where it refuses a
                // short road for its shape: a coarser area lacks the streets beside the photos.
                if result.isConfident || result.pivots { break }
            }
            if let best { byMode.append(best) }
        }
        var best = RouteFirstMatcher.preferred(byMode, comparing: planned.comparesModes, walked: planned.isPlannedWalk,
            seen: planned.modeIsSeen && planned.firmPoints.count >= parameters.seenModeMinimumFirmPositions, parameters: parameters)
        // A walk along the footpaths too fast to have been walked all the way (`AccessLegs.isTooFastForAWalk`)
        // is a walk to a road, a ride and a walk from it, when such a ride fits its time. Never a walk the
        // owner chose. Only the row's span and the legs' lengths are told: where the traveller got in and
        // out, and when, are not recorded.
        if parameters.splitsFastWalks, planned.mode == .walking, !planned.modeIsOwners, let walk = best, walk.isConfident,
           walk.mode == .walking, let route = walk.route,
           AccessLegs.isTooFastForAWalk(meters: route.distanceMeters, seconds: planned.elapsedSeconds) {
            var ride = planned.travelled(by: .driving)
            ride.walksToRoad = true
            for source in try offered(ride, .driving) {
                guard let roads = try prepared(source, .driving) else { continue }
                let started = Date()
                let split = try RouteFirstMatcher.matchWalkingToRoad(ride, prepared: roads, parameters: parameters.judgingByTime(),
                    fixedStart: fixed, fixedEnd: nil)
                counters.matches += 1; counters.matchSeconds += Date().timeIntervalSince(started)
                if let split, split.isConfident { best = split; sourceOfMode[.driving] = source; counters.splitWalks += 1; break }
            }
        }
        let level = depth[planned.id, default: 0]
        func replace(with parts: [RouteFirstJourney]) {
            pending.removeLast()
            // A part is seen only when its own photos' scenes show its mode.
            for part in parts.reversed() { depth[part.id] = level + 1; pending.append(part.seen(parameters: parameters)) }
            nextID += parts.count
            self.counters = counters
        }
        // Where the network is absent at an end, navigate the part that has roads.
        if let reachable = best?.reachable, level < 4, let inner = planned.between(reachable.first, reachable.last, id: nextID) {
            counters.trimmedJourneys += 1
            return replace(with: [inner])
        }
        // A route that fails on one stretch between two photos: navigate either side of it.
        if let leg = best?.brokenLeg, splitsAtGaps, level < 6,
           let parts = planned.split(around: leg.first, leg.last, nearbyMeters: parameters.nearbyMeters, firstID: nextID) {
            counters.legSplitJourneys += 1
            return replace(with: parts)
        }
        if !(best?.isConfident ?? false), splitsAtGaps, level < 4,
           let parts = planned.splitAtLongestGap(longerThan: parameters.bridgeSeconds, nearbyMeters: parameters.nearbyMeters, firstID: nextID) {
            counters.splitJourneys += 1
            return replace(with: parts)
        }
        var renavigated: (id: Int, result: RouteFirstResult)?
        if let best, best.isConfident, let start = best.route?.geometry.first {
            if let fixed, GeoMath.distance(fixed, start) < 1 { counters.sharedStarts += 1 }
            else if let fixed, GeoMath.distance(fixed, start) > 15, let earlier = endingAt[planned.start.observation.id] {
                // This journey could not start where the one before ended: ask that one to end here.
                let journey = earlier.journey.travelled(by: results[earlier.journey.id]?.mode ?? earlier.journey.mode)
                if let again = try match(journey, over: earlier.source, fixedStart: results[earlier.journey.id]?.route?.geometry.first,
                    fixedEnd: start, counting: &counters), again.isConfident, let moved = again.route?.geometry.last, GeoMath.distance(moved, start) < 1 {
                    renavigated = (earlier.journey.id, again)
                    counters.sharedEnds += 1
                }
            }
        }
        pending.removeLast()
        journeys.append(planned)
        defer { self.counters = counters }
        guard let best else { counters.noNetworkJourneys += 1; return }
        counters.modes[best.mode.rawValue, default: 0] += 1
        results[planned.id] = best
        if let source = sourceOfMode[best.mode] { sources[planned.id] = source }
        if let renavigated { results[renavigated.id] = renavigated.result }
        if best.isConfident, let start = best.route?.geometry.first, let end = best.route?.geometry.last {
            placedAnchors[planned.start.observation.id] = start
            placedAnchors[planned.end.observation.id] = end
            if let source = sourceOfMode[best.mode] { endingAt[planned.end.observation.id] = (planned, source) }
        }
    }

    /// The journey that holds a movement whole: it spans the movement's time and has its first position.
    public func journey(holding movement: MovementCandidate, firstPoint: TrackObservation) -> RouteFirstJourney? {
        parts(holding: movement, firstPoint: firstPoint).flatMap { $0.count == 1 ? $0[0].journey : nil }
    }

    /// The journeys a movement runs through, each with the positions its part runs between. Usually one
    /// journey holds it whole. A movement that begins on the first photo of a burst (the same instant
    /// and place, `TripAnalyzer.isSameInstant`) is held by a journey that starts at a later photo of
    /// it, measured from there. A movement a cut falls inside is held by the confident journeys that
    /// follow one another at its photos, ending and starting at the same one. Nil when no journey, or
    /// no such run of journeys, holds it.
    public func parts(holding movement: MovementCandidate, firstPoint: TrackObservation) -> [(journey: RouteFirstJourney, from: UUID, to: UUID)]? {
        guard let lastID = movement.pointIDs.last else { return nil }
        let inside = Set(movement.pointIDs)
        func entry(_ journey: RouteFirstJourney) -> UUID? {
            let start = journey.start.observation
            if start.timestamp <= firstPoint.timestamp, journey.points.contains(where: { $0.id == firstPoint.id }) { return firstPoint.id }
            return start.timestamp >= firstPoint.timestamp && TripAnalyzer.isSameInstant(firstPoint, start) ? start.id : nil
        }
        for journey in journeys {
            guard var from = entry(journey) else { continue }
            var current = journey, parts: [(journey: RouteFirstJourney, from: UUID, to: UUID)] = []
            while current.end.observation.timestamp < movement.end {
                let cut = current.end.observation
                guard inside.contains(cut.id), cut.id != from, results[current.id]?.isConfident == true,
                      let next = journeys.first(where: { $0.start.observation.id == cut.id && $0.end.observation.timestamp > cut.timestamp }),
                      results[next.id]?.isConfident == true else { break }
                parts.append((current, from, cut.id))
                current = next; from = cut.id
            }
            guard current.end.observation.timestamp >= movement.end else { continue }
            return parts + [(current, from, lastID)]
        }
        return nil
    }
}

extension RouteFirstDriver where Source: Equatable {
    /// Parts of a movement from journeys over different stored areas join when one begins this near
    /// where the one before ended: the same photo, put on each area's own copy of the road.
    static var joinMeters: Double { 15 }

    /// The slice of route for a movement, with the journeys it begins and ends in (the same unless a
    /// cut falls inside it). The piece is nil when the one journey holding it has no confident route.
    /// A movement run through by several journeys is held only when they took the same mode and each
    /// gives its part, and the parts join: over the same roads, or over different stored areas when each
    /// part begins within `joinMeters` of where the one before ended (at the photo they share).
    public func slice(of movement: MovementCandidate, firstPoint: TrackObservation, startingAt earlier: Double? = nil)
        -> (first: RouteFirstJourney, last: RouteFirstJourney, piece: RouteFirstPiece?, evidence: RouteFirstResult.Evidence?)? {
        guard let parts = parts(holding: movement, firstPoint: firstPoint), let head = parts.first, let tail = parts.last else { return nil }
        guard parts.count > 1 else {
            let result = results[head.journey.id]
            return (head.journey, head.journey, result?.piece(for: movement, from: head.from, to: head.to, startingAt: earlier), result?.evidence)
        }
        let held = parts.compactMap { part in results[part.journey.id] }
        guard held.count == parts.count, Set(held.map(\.mode)).count == 1 else { return nil }
        let pieces = zip(parts, held).enumerated().compactMap { index, pair in
            pair.1.piece(for: movement, from: pair.0.from, to: pair.0.to, startingAt: index == 0 ? earlier : nil)
        }
        guard pieces.count == parts.count else { return nil }
        for index in parts.indices.dropFirst() where sources[parts[index].journey.id] != sources[parts[index - 1].journey.id] {
            guard let end = pieces[index - 1].geometry.last, let start = pieces[index].geometry.first,
                  GeoMath.distance(end, start) <= Self.joinMeters else { return nil }
        }
        guard let piece = RouteFirstPiece.joined(pieces) else { return nil }
        return (head.journey, tail.journey, piece, held.contains { $0.evidence == .anchorsOnly } ? .anchorsOnly : .photos)
    }
}
