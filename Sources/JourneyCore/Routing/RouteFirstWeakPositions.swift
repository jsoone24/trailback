import Foundation

/// A recorded position that is not trustworthy as where its photo was taken. It is never deleted or
/// changed: it only stops splitting a journey, making a stay, or steering a route.
public struct RouteFirstWeakPosition: Codable, Equatable, Sendable {
    public enum Rule: String, Codable, CaseIterable, Sendable {
        /// The recorded accuracy is too wide to steer anything.
        case broad
        /// A position the app inferred, not a reading.
        case inferred
        /// A lone position that jumps away and back faster than anything on the ground.
        case loneJump
        /// Left and returned to with no time to turn round.
        case pingPong
        /// Held in one place, then an impossible jump: the earlier fix was kept while travelling.
        case heldRun
        /// The previous position again, seconds later, between moving neighbours.
        case staleRepeat
        /// Behind the previous position along the direction of travel.
        case backward
        /// A crawl between two cruise-speed neighbours.
        case crawlDip
        /// One device's lone position (or burst) on a ride that no road reaches in the time between the
        /// photos either side, while the road past it fits them: a wrong reading. Set by the matcher
        /// (`RouteFirstMatcher`), never by these rules.
        case unreachable
    }
    public let observationID: UUID
    public let rule: Rule
}

extension RouteFirstWeakPosition.Rule {
    /// The recorded position is an earlier fix of the same journey: the photo was taken further on.
    public var isStaleFix: Bool { self == .heldRun || self == .staleRepeat || self == .backward || self == .crawlDip }
    /// The photo is put where its time falls along the route: an earlier fix, or a reading no road reaches.
    public var isPlacedByTime: Bool { isStaleFix || self == .unreachable }
}

/// Pure and deterministic. Rules run in a fixed order and each sees only the positions the earlier
/// ones left firm, so one stale fix is explained once.
public enum RouteFirstWeakPositions {
    /// - Parameters:
    ///   - observations: one trip's positions, in any order; all cameras together.
    ///   - exempt: positions the owner set or trusts. They are never flagged.
    ///   - staleExitsForFetching: also flag stale exits (below). Only a hint for which roads to fetch, never
    ///     for drawing: from positions alone a wait at a station before a fast train, or another camera's
    ///     photos elsewhere, look the same, so a correct position can be flagged. Merging journeys across
    ///     them also gave fewer drawn roads and more wrinkles.
    public static func flags(_ observations: [TrackObservation], exempt: Set<UUID> = [],
                             parameters: RouteFirstParameters = .init(), staleExitsForFetching: Bool = false) -> [RouteFirstWeakPosition] {
        let ordered = RouteFirstJourneys.ordered(observations)
        var rules: [UUID: RouteFirstWeakPosition.Rule] = [:]
        func isOwners(_ point: TrackObservation) -> Bool {
            exempt.contains(point.id) || !point.origin.isPhotoEvidence || point.origin == .humanPhotoPlace
        }
        for point in ordered where !isOwners(point) {
            if point.origin == .automaticPhotoPlace { rules[point.id] = .inferred }
            else if let accuracy = point.accuracyMeters, accuracy > parameters.maximumAccuracyMeters { rules[point.id] = .broad }
        }
        func firm() -> [TrackObservation] { ordered.filter { rules[$0.id] == nil } }
        func meters(_ a: TrackObservation, _ b: TrackObservation) -> Double { GeoMath.distance(a.coordinate, b.coordinate) }
        func seconds(_ a: TrackObservation, _ b: TrackObservation) -> Double { b.timestamp.timeIntervalSince(a.timestamp) }
        /// Speed of a step, nil when the step is too long in time to describe the travel around it.
        func speed(_ a: TrackObservation, _ b: TrackObservation) -> Double? {
            let time = seconds(a, b)
            guard time > 0, time <= parameters.contextSeconds else { return nil }
            return meters(a, b) / time
        }

        // Lone jumps: the analyzer's own rule, over every camera together.
        do {
            let points = firm()
            for jump in RecallConnectorBuilder.loneJumps(points.map {
                .init(time: $0.timestamp, coordinate: $0.coordinate, pinned: isOwners($0))
            }) { rules[points[jump.index].id] = .loneJump }
        }

        // Ping-pong: A, B, A with no time to turn round (`pingPongSeconds` each way at
        // `pingPongMetersPerSecond` or more). B is the suspect unless the owner set it. A slower or
        // longer out-and-back is travel: a car does turn round.
        if parameters.flagsPingPong {
            var points = firm(), index = 1
            while index + 1 < points.count {
                let a = points[index - 1], b = points[index], c = points[index + 1]
                let out = meters(a, b), back = meters(b, c)
                let first = seconds(a, b), second = seconds(b, c)
                if !isOwners(b), out >= parameters.pingPongOutMeters, meters(a, c) <= parameters.pingPongReturnMeters,
                   first >= 0, second >= 0, first <= parameters.pingPongSeconds, second <= parameters.pingPongSeconds,
                   out >= parameters.pingPongMetersPerSecond * max(first, 1), back >= parameters.pingPongMetersPerSecond * max(second, 1) {
                    rules[b.id] = .pingPong
                    points.remove(at: index)
                } else { index += 1 }
            }
        }

        // Held run: a position kept for a while and then left by a jump nothing on the ground makes,
        // within reach of the run's own first position. The kept fix is every position of the run stamped
        // after the traveller must have left to be where the next one is, at the speed of the travel
        // that follows. Earlier ones may be a real stop at that place and stay firm.
        if parameters.flagsHeldRuns {
            let points = firm()
            var start = 0
            while start < points.count - 1 {
                var end = start
                while end + 1 < points.count, meters(points[start], points[end + 1]) <= parameters.heldMeters { end += 1 }
                defer { start = max(end, start + 1) }
                guard end > start, end + 1 < points.count, seconds(points[start], points[end]) >= parameters.heldSeconds else { continue }
                let last = points[end], next = points[end + 1]
                let exit = meters(last, next), time = seconds(last, next)
                guard exit >= parameters.heldExitMeters, time >= 0, time <= parameters.contextSeconds,
                      exit > parameters.impossibleMetersPerSecond * max(time, 1),
                      // The traveller can have covered the jump since the run began: a kept fix, not a teleport.
                      meters(points[start], next) <= parameters.impossibleMetersPerSecond * seconds(points[start], next) else { continue }
                let ceiling = RouteFirstMode.driving.ceilingMetersPerSecond
                let cruise = (end + 2 < points.count ? speed(next, points[end + 2]) : nil).map { min(max($0, parameters.movingMetersPerSecond), ceiling) } ?? ceiling
                let leftBy = parameters.heldRunsKeepTheStop ? next.timestamp.addingTimeInterval(-exit / cruise) : .distantPast
                for held in points[(start + 1)...end] where !isOwners(held) && held.timestamp > leftBy { rules[held.id] = .heldRun }
            }
        }

        // Stale repeat: the same position again while the vehicle kept moving on both sides.
        if parameters.flagsStaleRepeats {
            var points = firm(), index = 1
            while index < points.count {
                let a = points[index - 1], b = points[index]
                let gap = seconds(a, b)
                guard !isOwners(b), meters(a, b) <= parameters.repeatMeters, gap >= 0, gap <= parameters.repeatSeconds,
                      index >= 2, let before = speed(points[index - 2], a), before >= parameters.movingMetersPerSecond,
                      let next = points[(index + 1)...].first(where: { meters(a, $0) > parameters.repeatMeters }),
                      let after = speed(b, next), after >= parameters.movingMetersPerSecond else { index += 1; continue }
                rules[b.id] = .staleRepeat
                points.remove(at: index)
            }
        }

        // Backward step: B lies behind A on the line of travel P → A → C, and the vehicle kept moving.
        if parameters.flagsBackwardSteps {
            var points = firm(), index = 2
            while index + 1 < points.count {
                let p = points[index - 2], a = points[index - 1], b = points[index], c = points[index + 1]
                guard !isOwners(b), let before = speed(p, a), before >= parameters.movingMetersPerSecond,
                      let across = speed(a, c), across >= parameters.movingMetersPerSecond,
                      seconds(a, b) <= parameters.contextSeconds else { index += 1; continue }
                let plane = RouteFirstPlane(origin: a.coordinate)
                let toC = plane.point(c.coordinate), toB = plane.point(b.coordinate), fromP = plane.point(p.coordinate)
                let length = hypot(toC.x, toC.y)
                guard length >= parameters.backwardMeters else { index += 1; continue }
                let along = (toB.x * toC.x + toB.y * toC.y) / length
                let aside = abs(toB.x * toC.y - toB.y * toC.x) / length
                // P → A and A → C point the same way: one direction of travel, not a turn.
                let sameWay = -(fromP.x * toC.x + fromP.y * toC.y) > 0
                if sameWay, along <= -parameters.backwardMeters, aside <= max(50, 0.5 * -along) {
                    rules[b.id] = .backward
                    points.remove(at: index)
                } else { index += 1 }
            }
        }

        // Crawl dip: A → B far slower than the steps either side, which are at vehicle speed, and the
        // travel from A to the position after B was not slow.
        if parameters.flagsCrawlDips {
            var points = firm(), index = 2
            while index + 1 < points.count {
                let p = points[index - 2], a = points[index - 1], b = points[index], c = points[index + 1]
                guard !isOwners(b), let before = speed(p, a), let dip = speed(a, b), let after = speed(b, c),
                      let across = speed(a, c), seconds(a, b) > 0 else { index += 1; continue }
                let flank = min(before, after)
                if flank >= parameters.movingMetersPerSecond, dip < parameters.dipFraction * flank, across >= 0.5 * flank {
                    rules[b.id] = .crawlDip
                    points.remove(at: index)
                } else { index += 1 }
            }
        }
        // Stale exit: a position, with its burst, left by a step nothing on the ground makes, however long
        // it was kept. One of the two ends of that step is wrong. Leaving this one out must give a journey
        // a car can drive (from the position before it to the next two), and a slower one than leaving
        // out the next position instead: then this is likely an earlier fix kept while the travel went on.
        // A flight is not such a step. Flagged as a held run: the kept fix of the same journey.
        if staleExitsForFetching {
            var points = firm(), start = 1
            func pace(_ a: TrackObservation, _ b: TrackObservation) -> Double { meters(a, b) / max(seconds(a, b), 1) }
            while start + 2 < points.count {
                var end = start
                while end + 1 < points.count, meters(points[start], points[end + 1]) <= parameters.heldMeters { end += 1 }
                guard end + 2 < points.count else { break }
                let a = points[start - 1], last = points[end], c = points[end + 1], d = points[end + 2]
                let exit = meters(last, c)
                let leavingOut = max(pace(a, c), pace(c, d)), keeping = max(pace(a, points[start]), pace(last, d))
                let point = { (p: TrackObservation) in RecallConnectorBuilder.Point(time: p.timestamp, coordinate: p.coordinate) }
                guard exit >= parameters.heldExitMeters, seconds(last, c) >= 0, exit > parameters.impossibleMetersPerSecond * max(seconds(last, c), 1),
                      leavingOut < keeping, leavingOut <= RouteFirstMode.driving.ceilingMetersPerSecond,
                      !TaxiHops.isFlight(from: point(last), to: point(c)),
                      !points[start...end].contains(where: isOwners) else {
                    start = end + 1; continue
                }
                for held in points[start...end] { rules[held.id] = .heldRun }
                points.removeSubrange(start...end)
            }
        }
        return ordered.compactMap { point in rules[point.id].map { .init(observationID: point.id, rule: $0) } }
    }
}

/// A flat local map in metres around one position: enough for the short offsets these rules and the
/// vote compare, and far cheaper than spherical projection for every photo against every road edge.
struct RouteFirstPlane: Sendable {
    struct Point: Sendable { var x: Double; var y: Double }
    let origin: GeoCoordinate
    private let metersPerDegree = 6_371_008.8 * Double.pi / 180
    private let shrink: Double
    init(origin: GeoCoordinate) {
        self.origin = origin
        shrink = cos(origin.latitude * .pi / 180)
    }
    func point(_ coordinate: GeoCoordinate) -> Point {
        var east = coordinate.longitude - origin.longitude
        if east > 180 { east -= 360 } else if east < -180 { east += 360 }
        return Point(x: east * shrink * metersPerDegree, y: (coordinate.latitude - origin.latitude) * metersPerDegree)
    }
    func coordinate(_ point: Point) -> GeoCoordinate? {
        guard shrink > 1e-6 else { return nil }
        var longitude = origin.longitude + point.x / (shrink * metersPerDegree)
        if longitude > 180 { longitude -= 360 } else if longitude < -180 { longitude += 360 }
        return try? GeoCoordinate(latitude: origin.latitude + point.y / metersPerDegree, longitude: longitude)
    }
}
