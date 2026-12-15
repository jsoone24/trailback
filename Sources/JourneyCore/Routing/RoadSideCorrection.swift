import Foundation

/// One position a match moved onto a neighbouring way: where it was recorded, and the point of the
/// way the match uses instead. Inferred, kept only with the guess it belongs to; the recorded position
/// and the original file are never changed.
public struct RoadPositionAdjustment: Codable, Equatable, Sendable {
    public let observationID: UUID
    public let recorded: GeoCoordinate
    public let placed: GeoCoordinate
    /// Why a route-first journey put the photo there (`RouteFirstPlacement.Basis`); nil for a move onto
    /// a neighbouring way (`RoadSideCorrection`). A firm photo is moved at most 100 m. One placed by its
    /// time (`timeInterpolated`) recorded an earlier fix of the journey and can stand kilometres on; the
    /// map shows such a place however far it is, as an inferred one, over any fused estimate
    /// (`RouteFirstRoads.isShown`).
    public var basis: RouteFirstPlacement.Basis? = nil
    /// Why a photo placed by its time was not taken where it recorded: `unreachable` for a reading no
    /// road reaches in its time (`RouteFirstWeakPosition.Rule.unreachable`). The map shows that place
    /// however far it stands from the record, as an inferred one. Nil otherwise. (Optional, so libraries
    /// stay readable by earlier builds.)
    public var reason: RouteFirstWeakPosition.Rule? = nil
    public var movedMeters: Double { GeoMath.distance(recorded, placed) }
}

/// A position recorded a few metres to the side lands on a way the traveller was not on: the other
/// carriageway of a divided road, the far bank of a river, the footpath beyond a fence or a railway,
/// the other street of a one-way pair, a neighbouring railway line, another ferry's line. The match
/// then has to go to the next place the two ways join and come back. This rule finds two signs of that
/// in a match and says how far the positions involved may be moved to look for a way that fits; the
/// match is made again with the wider choice and kept only when `accepts` it.
///
/// - A leg that is a detour the means of travel could not have covered in the recorded time
///   (`detourLegs`).
/// - A position between two others that the way reaches and leaves by a detour (`outAndBackPoints`):
///   the way through it is several times the way past it. One turn-round does not look like this, as
///   moving the position there only moves the detour to the next leg. Such a position is a sign only
///   with something more (`signs`): a leg into or out of it that does not fit the recorded time, or,
///   standing alone between two positions that are not, a means of travel that does not leave its
///   way and come back to it. A car does (a stop on a dead end, on the street behind, on the limb of
///   a switchback): its single position with time for the way there and back is moved only onto the
///   opposing carriageway of the road it is on (`opposes`).
///
/// A recording error is corrected; a truthful record is never rewritten. So positions that agree
/// with each other and were reached in time stay where they were recorded, and of the ways to make
/// the match fit its times, the one that moves the fewest positions is taken (`correct`).
///
/// The same rule serves every means of travel; `Rule` holds what differs between them. It reads
/// nothing but the match itself: leg lengths, the recorded times and the recorded accuracy, and for
/// a car's single position the direction and the name of the two ways. Which ways a position may be
/// moved onto is decided by the network the match was made in (the ways the means of travel may use,
/// with their one-way directions), never by this rule.
enum RoadSideCorrection {
    static let version = "travel-side-v4"
    /// The version saved road matches of a car or a bicycle carry from before every means of travel
    /// was covered; a walk carried none.
    static let earlierRoadVersion = "road-side-v2"
    /// The versions saved road matches of every means of travel carry from before the fewest moves
    /// were looked for and a car's single position needed the opposing carriageway.
    static let earlierTravelVersions = ["travel-side-v3"]

    /// What the rule needs to know of one means of travel.
    struct Rule: Equatable, Sendable {
        let mode: TravelMode
        /// The fastest the mode's router lets anything travel, in metres a second: the speed envelope
        /// the triggers and the accept test are stated in.
        let envelopeMetersPerSecond: Double
        /// A match on roads carries the least time of each leg under its own profile (for a car, the
        /// speed of each road); a railway or ferry match is timed by its length at the envelope speed.
        let usesMatchTiming: Bool
        /// A leg is a detour when its way is `detourRatio` times, and this many metres more than, the
        /// straight distance between its ends. A walker's detour is shorter than a vehicle's.
        let detourExcessMeters: Double
        /// However small the recorded accuracy, a position may be moved this far, in metres. For a
        /// vehicle the distance to the other carriageway, street or line is set by the way, not by the
        /// receiver; a walker's position is held closer to its recorded accuracy.
        let minimumSearchMeters: Double
        /// The farthest a position is ever moved, in metres, measured from where it was recorded. A
        /// position farther than this from every other way is a poor fix, not one on the wrong side,
        /// and keeps its first match.
        let maximumMoveMeters: Double
        /// A walker or a cyclist crosses a bridge for one photo and comes back as a matter of course;
        /// a car, a train or a ferry does not leave its carriageway or line and return to it. For the
        /// first, a long way through a position is no sign by itself: only one that does not fit the
        /// recorded time at the envelope speed is (`suspects`).
        var turnsRoundFreely = false
        /// A single out-and-back position with time for the way there and back is moved only onto the
        /// opposing one-way carriageway of its own road (`opposes`). For a car: the drive to a far
        /// junction and back to a position on another way is also what a real stop there looks like.
        ///
        /// Not for a train or a ferry. A train that leaves its line for a neighbouring one, is
        /// photographed there once and is back on its line by the next photo has reversed twice at
        /// junctions within one ride, and a ferry has sailed another ferry's line and come back; no
        /// truthful record of either could be made up when this rule was reviewed. Their single
        /// position is moved whatever the time, as before.
        var aloneNeedsOpposingWay = false

        static let walking = Rule(mode: .walking, envelopeMetersPerSecond: RoadRouter.maximumWalkingMetersPerSecond, usesMatchTiming: true,
            detourExcessMeters: 200, minimumSearchMeters: 25, maximumMoveMeters: 60, turnsRoundFreely: true)
        static let cycling = Rule(mode: .cycling, envelopeMetersPerSecond: RoadRouter.maximumCyclingMetersPerSecond, usesMatchTiming: true,
            detourExcessMeters: 300, minimumSearchMeters: 40, maximumMoveMeters: 60, turnsRoundFreely: true)
        /// A car, a bus or a taxi.
        static let driving = Rule(mode: .road, envelopeMetersPerSecond: RoadRouter.maximumDrivingMetersPerSecond, usesMatchTiming: true,
            detourExcessMeters: 300, minimumSearchMeters: 40, maximumMoveMeters: 60, aloneNeedsOpposingWay: true)
        /// A train, a metro or a tram.
        static let rail = Rule(mode: .rail, envelopeMetersPerSecond: TransportNetworkRouter.maximumMetersPerSecond(.rail), usesMatchTiming: false,
            detourExcessMeters: 300, minimumSearchMeters: 40, maximumMoveMeters: 60)
        static let ferry = Rule(mode: .ferry, envelopeMetersPerSecond: TransportNetworkRouter.maximumMetersPerSecond(.ferry), usesMatchTiming: false,
            detourExcessMeters: 300, minimumSearchMeters: 40, maximumMoveMeters: 60)

        static func road(_ mode: RoadMode) -> Rule {
            switch mode { case .walking: walking; case .cycling: cycling; case .driving: driving }
        }
        /// Nil for a means of travel that follows no stored line.
        static func transport(_ mode: TravelMode) -> Rule? {
            switch mode { case .rail: rail; case .ferry: ferry; default: nil }
        }

        /// The least time each leg of a match takes.
        func minimumLegDurations(_ path: NetworkPath, lengths: [Double]) -> [TimeInterval] {
            usesMatchTiming ? path.minimumLegDurations : lengths.map { $0 / envelopeMetersPerSecond }
        }
        /// Could the match have been travelled in its recorded times? Unknown for a road match made
        /// without them.
        func exceedsRecordedTime(_ path: NetworkPath, minimum: [TimeInterval], durations: [TimeInterval]) -> Bool {
            usesMatchTiming ? path.feasibleUnderProfile == false : zip(minimum, durations).contains { $0 > $1 }
        }
    }

    /// A leg is a detour when its way is at least this many times the straight distance between its ends...
    static let detourRatio = 3.0
    /// A recorded accuracy is the radius the position lies in about two times out of three; the search
    /// looks this many times as far.
    static let accuracyReach = 3.0
    /// The corrected way must be at most this share of the detour.
    static let winShare = 0.5

    /// A way is a detour when it is `detourRatio` times, and the rule's `detourExcessMeters` more than,
    /// the straight distance between the positions it joins.
    static func isDetour(road: Double, straight: Double, rule: Rule = .driving) -> Bool {
        road >= detourRatio * straight && road - straight >= rule.detourExcessMeters
    }

    /// The length of each leg of a path, from one matched observation to the next.
    static func legLengths(_ path: NetworkPath) -> [Double]? {
        guard let vertices = path.matchedWaypointVertices, vertices.count >= 2, vertices.count == path.waypointNodeIDs.count,
              zip(vertices, vertices.dropFirst()).allSatisfy({ $0 <= $1 }),
              let first = vertices.first, let last = vertices.last, first >= 0, last < path.geometry.count else { return nil }
        return zip(vertices, vertices.dropFirst()).map { start, end in
            zip(path.geometry[start...end], path.geometry[start...end].dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) }
        }
    }

    /// The legs of the best match that are detours the means of travel could not have covered in the
    /// recorded time. Empty when the match fits its times: a traveller who had the time may really
    /// have gone round and come back.
    static func detourLegs(points: [TrackObservation], durations: [TimeInterval], path: NetworkPath, rule: Rule = .driving) -> [Int] {
        guard points.count >= 2, durations.count == points.count - 1, let lengths = legLengths(path), lengths.count == durations.count else { return [] }
        let minimum = rule.minimumLegDurations(path, lengths: lengths)
        guard minimum.count == durations.count, rule.exceedsRecordedTime(path, minimum: minimum, durations: durations) else { return [] }
        return lengths.indices.filter { leg in
            let straight = GeoMath.distance(points[leg].coordinate, points[leg + 1].coordinate)
            return minimum[leg] > durations[leg] && isDetour(road: lengths[leg], straight: straight, rule: rule)
        }
    }

    /// The positions between two others that the best match reaches and leaves by a detour: the way
    /// into and out of the position is `detourRatio` times, and the rule's excess more than, the two
    /// straight distances together. The recorded time plays no part; `accepts` decides.
    static func outAndBackPoints(points: [TrackObservation], path: NetworkPath, rule: Rule = .driving) -> [Int] {
        guard points.count >= 3, let lengths = legLengths(path), lengths.count == points.count - 1 else { return [] }
        return (1..<points.count - 1).filter { index in
            isDetour(road: lengths[index - 1] + lengths[index],
                     straight: GeoMath.distance(points[index - 1].coordinate, points[index].coordinate)
                        + GeoMath.distance(points[index].coordinate, points[index + 1].coordinate), rule: rule)
        }
    }

    /// What a match shows of positions on the wrong way, as the rule acts on it.
    struct Signs: Equatable {
        /// The detour legs that do not fit their recorded time. One end of each has to move.
        var legs: [Int] = []
        /// The out-and-back positions that may be moved.
        var through: [Int] = []
        /// Those of `through` that stand alone and are taken on their own word: each has to move.
        var alone: [Int] = []
        /// Those of `alone` with time for the way there and back.
        var unhurried: [Int] = []
        /// The leg into the first and the leg out of the last of out-and-back positions that follow
        /// each other (or of a walker's or a cyclist's single one), where it does not fit its recorded
        /// time, detour or not. One end of each has to move, and the leg has to fit its time afterwards.
        var hurried: [Int] = []
        var isEmpty: Bool { legs.isEmpty && through.isEmpty }
    }

    /// The two signs together.
    ///
    /// An out-and-back position is taken on its own word only when it stands alone between two
    /// positions that are not, and the means of travel does not turn round as a matter of course
    /// (`Rule.turnsRoundFreely`). Positions that follow each other and are each reached and left by a
    /// detour say the same thing twice: the traveller went there, took more than one photo and came
    /// back. They, and any such position of a walker or a cyclist, are suspects only when the leg
    /// into them or the leg out of them is longer than the means of travel could cover in its
    /// recorded time. Which of them is then moved is for `correct` to find: as few as will do, so
    /// those that agree with each other and were reached in time stay.
    static func signs(points: [TrackObservation], durations: [TimeInterval], path: NetworkPath, rule: Rule) -> Signs {
        var result = Signs(legs: detourLegs(points: points, durations: durations, path: path, rule: rule))
        let candidates = outAndBackPoints(points: points, path: path, rule: rule)
        guard !candidates.isEmpty, let lengths = legLengths(path), lengths.count == durations.count else { return result }
        let minimum = rule.minimumLegDurations(path, lengths: lengths)
        var run: [Int] = []
        func close() {
            guard let first = run.first, let last = run.last else { return }
            let tooFast = minimum.count == durations.count ? Set([first - 1, last]).sorted().filter { minimum[$0] > durations[$0] } : []
            if run.count == 1 && !rule.turnsRoundFreely {
                result.through += run; result.alone += run
                if tooFast.isEmpty { result.unhurried += run }
            } else if !tooFast.isEmpty {
                result.through += run; result.hurried += tooFast
            }
            run = []
        }
        for index in candidates {
            if let last = run.last, index != last + 1 { close() }
            run.append(index)
        }
        close()
        return result
    }

    /// `signs`, as the legs and the positions that may be moved for them.
    static func suspects(points: [TrackObservation], durations: [TimeInterval], path: NetworkPath, rule: Rule) -> (legs: [Int], through: [Int]) {
        let found = signs(points: points, durations: durations, path: path, rule: rule)
        return (found.legs, found.through)
    }

    /// May the match move this position? Never one the owner placed, confirmed or trusts as recorded,
    /// and never a position the app already estimated.
    static func isMovable(_ point: TrackObservation, trustedPhotoIDs: Set<UUID>) -> Bool {
        guard point.origin == .photoGPS || point.origin.isTrackEvidence else { return false }
        if let photo = point.recallPhotoID, trustedPhotoIDs.contains(photo) { return false }
        return true
    }

    /// How far around each end of the detour legs, and each out-and-back position, to look for other
    /// ways, by position in `points`: three times the recorded accuracy, no less than the rule's
    /// minimum and no more than its cap; the cap when no accuracy was recorded.
    static func searchRadii(points: [TrackObservation], legs: [Int], through: [Int] = [], trustedPhotoIDs: Set<UUID>,
                            rule: Rule = .driving) -> [Int: Double] {
        var radii: [Int: Double] = [:]
        for index in Set(legs.flatMap { [$0, $0 + 1] } + through) where points.indices.contains(index) && isMovable(points[index], trustedPhotoIDs: trustedPhotoIDs) {
            let accuracy = points[index].accuracyMeters.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            radii[index] = min(rule.maximumMoveMeters, max(rule.minimumSearchMeters, accuracy.map { accuracyReach * $0 } ?? rule.maximumMoveMeters))
        }
        return radii
    }

    /// A clear win only. Every detour leg of the first match is now at most half as long, at least the
    /// rule's excess shorter, no longer a detour by `isDetour`, and can be covered in its recorded time;
    /// the same holds for the two legs of every out-and-back position of `through` taken together (the
    /// positions that were moved, and those that had to be); and the whole way is that much shorter,
    /// so a detour that only moved to another leg wins nothing. Every leg of `timed` fits its recorded
    /// time, and no leg that fitted its time in the first match has stopped fitting it: positions
    /// reached in time are not paid for with a leg that was not.
    ///
    /// Moving positions together must not make a hop look possible for a means of travel it is not
    /// possible for: the straight distance between the recorded positions of each such leg must itself
    /// fit the recorded time at the rule's envelope speed. So a walk is never preferred to a drive
    /// because two positions were moved towards each other.
    static func accepts(_ corrected: NetworkPath, over original: NetworkPath, points: [TrackObservation], legs: [Int], through: [Int] = [],
                        timed: [Int] = [], durations: [TimeInterval], rule: Rule = .driving) -> Bool {
        guard !(legs.isEmpty && through.isEmpty && timed.isEmpty), let before = legLengths(original), let after = legLengths(corrected),
              before.count == durations.count, after.count == durations.count, points.count == durations.count + 1,
              corrected.distanceMeters > 0,
              original.distanceMeters - corrected.distanceMeters >= rule.detourExcessMeters,
              through.allSatisfy({ $0 >= 1 && $0 < durations.count }), (legs + timed).allSatisfy(durations.indices.contains) else { return false }
        let minimum = rule.minimumLegDurations(corrected, lengths: after), earlier = rule.minimumLegDurations(original, lengths: before)
        guard minimum.count == durations.count else { return false }
        func fits(_ leg: Int) -> Bool {
            minimum[leg] <= durations[leg]
                && GeoMath.distance(points[leg].coordinate, points[leg + 1].coordinate) <= rule.envelopeMetersPerSecond * durations[leg]
        }
        func wins(_ span: ClosedRange<Int>) -> Bool {
            let was = before[span].reduce(0, +), now = after[span].reduce(0, +)
            let straight = span.reduce(0.0) { $0 + GeoMath.distance(points[$1].coordinate, points[$1 + 1].coordinate) }
            return now <= winShare * was && was - now >= rule.detourExcessMeters && !isDetour(road: now, straight: straight, rule: rule)
                && span.allSatisfy(fits)
        }
        let kept = earlier.count != durations.count || durations.indices.allSatisfy { earlier[$0] > durations[$0] || minimum[$0] <= durations[$0] }
        return kept && legs.allSatisfy { wins($0...$0) } && through.allSatisfy { wins(($0 - 1)...$0) } && timed.allSatisfy(fits)
    }

    /// No position is moved farther than its search radius: each suspect position the corrected match
    /// places on another point than the first match did lies within its radius. And the positions that
    /// were not suspect are not pushed away to make the others fit: each keeps its point, or takes one
    /// no farther from where it was recorded. Two positions recorded on the far side are evidence the
    /// traveller was there; moving one does not move the other.
    static func withinReach(radii: [Int: Double], original: [NetworkSnap], corrected: [NetworkSnap]) -> Bool {
        guard original.count == corrected.count, radii.keys.allSatisfy({ original.indices.contains($0) }) else { return false }
        return original.indices.allSatisfy { index in
            let before = original[index], after = corrected[index]
            if before.wayID == after.wayID && before.coordinate == after.coordinate { return true }
            return after.distanceMeters <= (radii[index] ?? before.distanceMeters + unmovedSlackMeters)
        }
    }
    /// Rounding room for a position that was not suspect and takes another point as near as its own.
    static let unmovedSlackMeters = 0.5

    /// The positions the corrected match uses on another way than the first match did.
    static func adjustments(points: [TrackObservation], radii: [Int: Double], original: [NetworkSnap], corrected: [NetworkSnap]) -> [RoadPositionAdjustment] {
        guard original.count == points.count, corrected.count == points.count else { return [] }
        return radii.keys.sorted().compactMap { index in
            let before = original[index], after = corrected[index]
            guard before.wayID != after.wayID, before.coordinate != after.coordinate else { return nil }
            return RoadPositionAdjustment(observationID: points[index].id, recorded: points[index].coordinate, placed: after.coordinate)
        }
    }

    /// A match made again with positions moved off the wrong way.
    struct Correction {
        let attachment: NetworkAttachment
        let paths: [NetworkPath]
        let adjustments: [RoadPositionAdjustment]
    }

    /// Are these the two carriageways of one divided road? Both ways are one-way for a car, they run
    /// against each other where the two points lie (within `opposingDegrees` of opposite), and where
    /// both carry a name or a number they share one. Each point is looked up in the network it was
    /// matched in. Side by side they are already: the second lies within reach of the first.
    static func opposes(_ first: NetworkSnap, in network: RoadNetwork, _ second: NetworkSnap, in other: RoadNetwork) -> Bool {
        func heading(_ snap: NetworkSnap, _ network: RoadNetwork) -> (east: Double, north: Double, labels: Set<String>)? {
            guard let way = network.ways.first(where: { $0.id == snap.wayID }), let position = way.nodeIDs.firstIndex(of: snap.nodeID),
                  let from = network.nodes[way.nodeIDs[max(0, position - 1)]]?.coordinate,
                  let to = network.nodes[way.nodeIDs[min(way.nodeIDs.count - 1, position + 1)]]?.coordinate else { return nil }
            let directions = NetworkAccess.directions(tags: way.tags, mode: .driving)
            guard directions.count == 1, let direction = directions.first else { return nil }
            let sign = direction == .forward ? 1.0 : -1.0
            let east = (to.longitude - from.longitude) * cos(snap.coordinate.latitude * .pi / 180), north = to.latitude - from.latitude
            let length = (east * east + north * north).squareRoot()
            guard length > 0 else { return nil }
            return (sign * east / length, sign * north / length, Set(["name", "ref"].compactMap { way.tags[$0] }.filter { !$0.isEmpty }))
        }
        guard first.wayID != second.wayID, let a = heading(first, network), let b = heading(second, other) else { return false }
        guard a.labels.isEmpty || b.labels.isEmpty || !a.labels.isDisjoint(with: b.labels) else { return false }
        return a.east * b.east + a.north * b.north <= -cos(opposingDegrees * .pi / 180)
    }
    /// Two carriageways of one road run within this many degrees of opposite to each other.
    static let opposingDegrees = 30.0
    /// At most this many trial matches look for fewer moves than the first one made.
    static let maximumFewerMoveTrials = 12
    /// Debug builds under test only (`RoutingTuning.verifies`): the rounds of fewer-move trials that tried
    /// two or more sets side by side, by the id of the first position matched, so a test can tell the
    /// side-by-side path was taken.
    static let sideBySideRounds = Tally()
    final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [UUID: Int] = [:]
        func note(_ id: UUID) { lock.lock(); counts[id, default: 0] += 1; lock.unlock() }
        func count(_ id: UUID) -> Int { lock.lock(); defer { lock.unlock() }; return counts[id] ?? 0 }
    }

    /// The whole rule for one match, the same for every means of travel. `first` is the best match of
    /// `points` through `matched`, in the network `index` holds for that means of travel. Only a match
    /// that shows one of the two signs is matched again, once with a single shortest search and, when
    /// that is accepted, once more in full by `search` (with a limit of one for the trial, none for the
    /// full search; nil when the search could not finish). Nil leaves the first match as it is.
    ///
    /// The trial lets every suspect position use the other ways within its reach. When it moves more
    /// positions than the signs need (one end of each leg that does not fit, each single position),
    /// smaller sets of positions are tried, fewest first, the others held on the ways they were
    /// matched to: the one move a crossing is kept by is preferred to the two it is erased by.
    static func correct(_ first: NetworkPath, matched: NetworkAttachment, points: [TrackObservation], durations: [TimeInterval],
                        rule: Rule, maximumSnapDistance: Double, index: NetworkSnapper.Index, trustedPhotoIDs: () throws -> Set<UUID>,
                        width: Int = 1, limits: [Double]? = nil,
                        search: (NetworkAttachment, Int?) throws -> [NetworkPath]?) throws -> Correction? {
        guard matched.snaps.count == points.count else { return nil }
        var found = signs(points: points, durations: durations, path: first, rule: rule)
        guard !found.isEmpty else { return nil }
        let reach = searchRadii(points: points, legs: found.legs, through: found.through, trustedPhotoIDs: try trustedPhotoIDs(), rule: rule)
        guard !reach.isEmpty else { return nil }
        let wider = try index.attach(points.map(\.coordinate), maximumDistance: maximumSnapDistance, wideningWays: reach, limits: limits)
        guard wider.snaps.count == points.count else { return nil }
        func chosen(_ match: NetworkAttachment, _ path: NetworkPath) -> [NetworkSnap] {
            zip(match.snaps, path.waypointNodeIDs).compactMap { group, id in group.first { $0.nodeID == id } }
        }
        let original = chosen(matched, first)
        guard original.count == points.count else { return nil }
        func isMatched(_ snap: NetworkSnap, at position: Int) -> Bool {
            matched.snaps[position].contains { $0.wayID == snap.wayID && $0.edgeIndex == snap.edgeIndex && $0.fraction == snap.fraction }
        }
        // A car's single position with time for the way there and back may only use the opposing
        // carriageway of its own road. With none within reach it is no sign: it stays as recorded
        // and takes no part in what follows.
        var choices = wider.snaps
        if rule.aloneNeedsOpposingWay {
            for position in found.unhurried {
                choices[position] = choices[position].filter {
                    isMatched($0, at: position) || opposes(original[position], in: matched.network, $0, in: wider.network)
                }
                guard !choices[position].contains(where: { !isMatched($0, at: position) }) else { continue }
                found.through.removeAll { $0 == position }; found.alone.removeAll { $0 == position }
            }
            guard !found.isEmpty else { return nil }
        }
        let plan = found
        let suspect = Set(plan.legs.flatMap { [$0, $0 + 1] } + plan.through)
        // The positions with another way within reach than the one the first match put them on.
        let open = Set(reach.keys.filter { position in
            suspect.contains(position) && choices[position].contains { $0.wayID != original[position].wayID }
        })
        // No way within reach of any of them that the first match could not choose already: the
        // detour is not a position on the wrong way. And every leg that does not fit needs an end
        // that can move, every single position itself.
        let required = Set(plan.alone), pairs = Set(plan.legs + plan.hurried).sorted().map { [$0, $0 + 1].filter(open.contains) }
        guard open.contains(where: { !Set(choices[$0].map(\.wayID)).isSubset(of: matched.snaps[$0].map(\.wayID)) }),
              required.isSubset(of: open), !pairs.contains(where: \.isEmpty) else { return nil }

        typealias Attempt = (attachment: NetworkAttachment, paths: [NetworkPath], moved: [RoadPositionAdjustment])
        /// The match with only `moving` free to use other ways, and what it moved; nil when it is
        /// not accepted.
        func attempt(_ moving: Set<Int>, limit: Int?) throws -> Attempt? {
            let snaps = choices.indices.map { position in
                moving.contains(position) ? choices[position] : choices[position].filter { isMatched($0, at: position) }
            }
            guard !snaps.contains(where: \.isEmpty) else { return nil }
            let attachment = NetworkAttachment(network: wider.network, snaps: snaps, provenDisconnected: wider.provenDisconnected, base: wider.base)
            guard let paths = try search(attachment, limit), let path = paths.first else { return nil }
            let placed = chosen(attachment, path), radii = reach.filter { moving.contains($0.key) }
            guard withinReach(radii: radii, original: original, corrected: placed) else { return nil }
            let moved = adjustments(points: points, radii: radii, original: original, corrected: placed)
            let movedPositions = Set(moved.compactMap { move in points.firstIndex { $0.id == move.observationID } })
            guard accepts(path, over: first, points: points, legs: plan.legs,
                          through: plan.through.filter { required.contains($0) || movedPositions.contains($0) },
                          timed: plan.hurried, durations: durations, rule: rule) else { return nil }
            return (attachment, paths, moved)
        }
        // One shortest search decides; the alternatives are searched only for a match that is kept.
        guard let trial = try attempt(open, limit: 1) else { return nil }
        var moving = open
        // Fewer moves that do as well: every set of positions smaller than what the trial moved that
        // has the single positions and an end of each leg that does not fit, smallest first; of one
        // size, the match of least cost.
        let optional = open.subtracting(required).sorted()
        if trial.moved.count > required.count, optional.count <= 16 {
            var trials = 0
            for size in 0..<(trial.moved.count - required.count) where trials < maximumFewerMoveTrials {
                // The sets of one size are tried side by side, as many as the trials left allow, and
                // kept in their order: the first of least moves and cost wins, as one by one.
                let candidates = Array(combinations(optional, size).lazy.map { required.union($0) }
                    .filter { candidate in pairs.allSatisfy { !candidate.isDisjoint(with: $0) } }
                    .prefix(maximumFewerMoveTrials - trials))
                trials += candidates.count
                if RoutingTuning.verifies, width > 1, candidates.count > 1, let first = points.first { sideBySideRounds.note(first.id) }
                try Task.checkCancellation()
                let tried = try ParallelWork.orderedMap(candidates, width: width) { candidate in
                    Result { try attempt(candidate, limit: 1) }
                }
                var best: (moving: Set<Int>, count: Int, cost: Double)?
                for (candidate, outcome) in zip(candidates, tried) {
                    guard let fewer = try outcome.get(), fewer.moved.count < trial.moved.count, let path = fewer.paths.first else { continue }
                    if best.map({ (fewer.moved.count, path.matchingCost) < ($0.count, $0.cost) }) ?? true {
                        best = (candidate, fewer.moved.count, path.matchingCost)
                    }
                }
                if let best { moving = best.moving; break }
            }
        }
        // With more ways to choose from, an alternative may put two positions on one point: a way of
        // no length, which is no match. The accepted first one is never such.
        var kept = try attempt(moving, limit: nil)
        if kept == nil, moving != open { kept = try attempt(open, limit: nil) }
        guard let kept else { return nil }
        return Correction(attachment: kept.attachment, paths: kept.paths.filter { $0.geometry.count >= 2 && $0.distanceMeters > 0 }, adjustments: kept.moved)
    }

    /// Every choice of `count` of `items`, in their order.
    static func combinations(_ items: [Int], _ count: Int) -> [[Int]] {
        guard count > 0 else { return [[]] }
        guard count <= items.count else { return [] }
        return items.indices.flatMap { index in
            combinations(Array(items[(index + 1)...]), count - 1).map { [items[index]] + $0 }
        }
    }
}
