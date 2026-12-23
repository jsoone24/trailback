import Foundation
import Crypto
#if canImport(os)
import os
#endif

/// How the route-first matcher's roads sit among the stored road proposals. A journey's confident route
/// is cut back into today's movements and each slice is saved as an ordinary `RoadRouteProposal`, so
/// the map draws it as the dashed road guess it already knows. Earlier per-movement proposals are
/// never changed or deleted: a slice saved under these signatures is simply the first choice.
enum RouteFirstRoads {
    static let version = "route-first-v4"
    static let signaturePrefix = version + ":"
    /// How a finished matching is cut into movements (`RouteFirstDriver.parts(holding:firstPoint:)`).
    /// Part of the inputs, so trips matched under older rules are cut again; the prefix stays.
    /// 4: a slice names every area its line comes from, and the photos' devices are told apart by folder.
    /// 5: photos of one instant are put in order by what they are, not by their ids (`TripAnalyzer.inChainOrder`).
    /// 6: a long way is offered the wider of two areas that hold as much of its line (`RouteFirstNetworks.offered`).
    /// 7: a ride the owner chose (or a walk too fast to be one) walks to and from its roads (`AccessLegs`)
    /// and is judged by its time, not by the straight line.
    static let slicingVersion = 7
    static let method = "route-first-v1; the journey's inferred route cut to this move, not an observed route"
    static let assumptions = [
        "The whole journey between two anchors was navigated on the stored network first; this is the part of that route between the move's first and last photo.",
        "Photos chose among the network's routes and are placed on the chosen one; a stale position is placed by its time. Recorded positions are kept.",
        "The route was judged for the whole journey: its length against the photo-order line and its time at the mode's speed envelope (driving up to 1.5 times the road-class estimate).",
        "Geometry follows the imported OSM way nodes; data completeness and historical road state are not guaranteed."]

    /// `inputs` names what the journeys were planned from (the analysis, the positions the owner trusts,
    /// the modes the owner saved, the method's parameters); `catalog` the stored areas they could be
    /// navigated over. The signature of the newest row says which matching was saved last, so the next
    /// computation knows whether there is anything to match. It does not decide what is drawn: a
    /// movement's newest row of its analysis is its slice until a later matching replaces it or takes it
    /// back, so one choice of the owner's for one hop does not take every other road off the map.
    static func signature(inputs: String, catalog: String) -> String { signaturePrefix + inputs + ":" + catalog }

    /// What a movement falls back on when its journey has no confident route: the road matched earlier
    /// for the movement alone, but only one that is not a wrinkle and fits its recorded time. Chosen by
    /// comparing both with `replay-route-first --compute`: against drawing
    /// nothing there it gave more movements a road line, none of them a wrinkle, at the price of a few
    /// more photos where two lines meet more than 15 m apart. Since then a move the owner has not chosen a
    /// mode for also falls back on a road up to the matcher's ratio when none passes the fallback ratio
    /// (see `fallbackWrinkleRatio`), so the replay's counts include those roads.
    enum Fallback: Sendable { case earlierRoad, nothing }
    static let fallback = Fallback.earlierRoad

    /// A road much longer than the line through the positions it joins: more than `ratio` times that
    /// line and at least 300 m longer, or on a shorter line at least that line's length longer, never
    /// less than `floor` (`RouteFirstParameters.wrinkleExcess(over:floor:)`). At 1.5 times, the replay's
    /// measure and the one a fallback road must pass. A journey's slice is held to the matcher's own bound
    /// for a stretch between two placed photos: `RouteFirstParameters.confidentWrinkleRatio` with the
    /// floor at the whole `RouteFirstParameters.wrinkleExcess`, so a road the matcher accepted is not
    /// withheld again by a stricter rule. On the map a fallback road at 1.5 to 2 times is still drawn for a
    /// move the owner has not chosen a mode for, when no road passes the stricter test
    /// (`recallRoadCandidateLayers`' second pass); the matching itself keeps this ratio.
    static let fallbackWrinkleRatio = 1.5
    /// The shortest straight line a move the owner has not chosen a mode for must span before a road of
    /// its guessed mode that does not fit the photo times is drawn: the shortest such road, at most
    /// `fallbackWrinkleRatio` times the line and not pivoting where no photo is, the road the owner's
    /// click on the mode draws. A road too slow for the time between two photos most often means the
    /// photos' positions or clocks are off, not that the road was not taken. Below a kilometre that is
    /// what the jump itself is: such a move is typically a jump of 100 to 500 m
    /// in a few seconds to a minute, a phone's position settling, which a road would turn into a
    /// detour that never happened. A kilometre is several times the error of such a reading, so a move
    /// that long was really travelled, and only its pace on the road is in doubt.
    static let unfittingGuessMinimumMeters = 1_000.0
    static func isWrinkle(roadMeters: Double, straightMeters: Double, ratio: Double = fallbackWrinkleRatio,
                          floor: Double = RouteFirstParameters.wrinkleExcessFloor) -> Bool {
        roadMeters > ratio * straightMeters && roadMeters - straightMeters > RouteFirstParameters.wrinkleExcess(over: straightMeters, floor: floor)
    }

    /// Whether a road no photo between its ends confirms is refused for its shape
    /// (`RouteFirstParameters.refusesUnconfirmedPivots`): `photos` are the positions it joins, in order.
    /// A photo between them counts as confirming only farther than `pivotClearMeters` from both ends:
    /// nearer, it is an end recorded again.
    static func isUnconfirmedPivot(_ line: [GeoCoordinate], photos: [GeoCoordinate], parameters: RouteFirstParameters = .init()) -> Bool {
        guard parameters.refusesUnconfirmedPivots, let first = photos.first, let last = photos.last else { return false }
        let confirmed = photos.dropFirst().dropLast().contains { photo in
            GeoMath.distance(photo, first) > parameters.pivotClearMeters && GeoMath.distance(photo, last) > parameters.pivotClearMeters
        }
        return !confirmed && pivots(line, photos: photos, parameters: parameters)
    }

    /// Whether a road of at most `pivotLongestRouteMeters` turns by `pivotTurnDegrees` or more at a
    /// vertex farther than `pivotClearMeters` from every one of `photos`. The turn is measured between
    /// the points `pivotArmMeters` back and ahead along the road, so it is the same however densely the
    /// map drew the corner, and a vertex nearer an end than that along the road is no corner.
    static func pivots(_ line: [GeoCoordinate], photos: [GeoCoordinate], parameters: RouteFirstParameters = .init()) -> Bool {
        guard line.count >= 3 else { return false }
        let plane = RouteFirstPlane(origin: line[0])
        let points = line.map(plane.point)
        var along = [0.0]
        for (a, b) in zip(points, points.dropFirst()) { along.append(along[along.count - 1] + hypot(b.x - a.x, b.y - a.y)) }
        let length = along[along.count - 1], arm = parameters.pivotArmMeters
        guard length <= parameters.pivotLongestRouteMeters, length >= 2 * arm, arm > 0 else { return false }
        // The point `meters` along the road, found from the segment that holds it.
        func at(_ meters: Double) -> RouteFirstPlane.Point {
            var segment = 1
            while segment < along.count - 1, along[segment] < meters { segment += 1 }
            let a = points[segment - 1], b = points[segment], span = along[segment] - along[segment - 1]
            let t = span > 0 ? min(1, max(0, (meters - along[segment - 1]) / span)) : 0
            return .init(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        for index in 1..<(line.count - 1) where along[index] >= arm && length - along[index] >= arm {
            let corner = line[index]
            guard photos.allSatisfy({ GeoMath.distance($0, corner) > parameters.pivotClearMeters }) else { continue }
            let here = points[index], behind = at(along[index] - arm), ahead = at(along[index] + arm)
            let back = (x: behind.x - here.x, y: behind.y - here.y), out = (x: ahead.x - here.x, y: ahead.y - here.y)
            let size = hypot(back.x, back.y) * hypot(out.x, out.y)
            guard size > 0 else { continue }
            // The turn is the angle between the way in (from `behind`) and the way out (to `ahead`).
            let cosine = -(back.x * out.x + back.y * out.y) / size
            if acos(min(1, max(-1, cosine))) * 180 / .pi >= parameters.pivotTurnDegrees { return true }
        }
        return false
    }
    static func straightMeters(_ points: [TrackObservation]) -> Double {
        zip(points, points.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0.coordinate, $1.1.coordinate) }
    }

    /// The farthest the map stands a photo from where it recorded on a journey's say: the distance a
    /// firm photo is placed within (`RouteFirstParameters.maximumPlacementMeters`). A photo the matcher
    /// placed farther away by its time (it read the record as an earlier position of the journey) keeps
    /// that place with its slice, as an inference, and is shown where it recorded. A reading no road
    /// reaches in its time (`RoadPositionAdjustment.reason`) is shown at its place however far: where it
    /// recorded, nobody could have been.
    static let maximumShownMoveMeters = 100.0

    /// A move is shown when it is short, or when the photo's own reading is no reliable fix (a stale,
    /// repeated or unreachable reading) and the route put it where its time falls: the photo stands on the
    /// drawn line, not at a fused estimate far from it, and is drawn as an inferred position.
    static func isShown(_ move: RoadPositionAdjustment) -> Bool {
        move.movedMeters <= maximumShownMoveMeters || move.basis == .timeInterpolated
    }

    /// Where a drawn slice stands its photos, by observation: only a position the photo still records,
    /// never one the owner trusts or placed since, and never farther than `maximumShownMoveMeters` but
    /// for a reading no road reaches.
    static func places(of slice: RoadRouteProposal, observations: [UUID: TrackObservation], trustedPhotoIDs: Set<UUID>) -> [UUID: GeoCoordinate] {
        var places: [UUID: GeoCoordinate] = [:]
        for move in slice.positionAdjustments ?? [] where isShown(move) {
            guard places[move.observationID] == nil, let point = observations[move.observationID], point.coordinate == move.recorded,
                  RoadSideCorrection.isMovable(point, trustedPhotoIDs: trustedPhotoIDs) else { continue }
            places[move.observationID] = move.placed
        }
        return places
    }

    /// The positions of `places` the slice stands at an inferred place far from a reading no road reaches.
    static func unreachable(in slice: RoadRouteProposal) -> Set<UUID> {
        Set((slice.positionAdjustments ?? []).filter { isShown($0) && $0.reason == .unreachable }.map(\.observationID))
    }

    /// The positions of `places` the slice stands where their time falls on its route (a stale or repeated
    /// reading, or one no road reaches): inferred places.
    static func placedByTime(in slice: RoadRouteProposal) -> Set<UUID> {
        Set((slice.positionAdjustments ?? []).filter { isShown($0) && $0.basis == .timeInterpolated }.map(\.observationID))
    }

    /// Whether a journey travelled on through the stretch between two of its movements that the
    /// analysis holds no movement for, `meters` along its route: a stale fix made it look like a stay.
    /// The stretch holds a stale fix (`RouteFirstWeakPosition.Rule.isStaleFix`), every other position in
    /// it is the fix the movement before ended on recorded again, and the route is covered in its time
    /// at vehicle speed or more and within the mode's ceiling. A stay of firm positions, of positions the
    /// app placed, or a stop the kept fix only followed, stays a stay.
    static func drivesThrough(meters: Double, from start: Date, to end: Date, endedAt last: TrackObservation?, positions: [TrackObservation],
                              staleFixes: Set<UUID>, mode: RouteFirstMode, parameters: RouteFirstParameters) -> Bool {
        let seconds = end.timeIntervalSince(start)
        guard meters > 0, seconds > 0, meters >= parameters.movingMetersPerSecond * seconds, meters <= mode.ceilingMetersPerSecond * seconds,
              let last else { return false }
        let inside = positions.filter { $0.timestamp > start && $0.timestamp < end }
        return inside.contains { staleFixes.contains($0.id) } && inside.allSatisfy {
            staleFixes.contains($0.id) || GeoMath.distance($0.coordinate, last.coordinate) <= parameters.heldMeters
        }
    }

    static func digest(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The content two saved slices of one movement must share for the second not to be written.
    static func sameContent(_ a: RoadRouteProposal, _ b: RoadRouteProposal) -> Bool {
        a.movementID == b.movementID && a.mode == b.mode && a.datasetID == b.datasetID && a.datasetDigest == b.datasetDigest
            && a.points == b.points && a.positionAdjustments == b.positionAdjustments && a.routeStart == b.routeStart && a.otherAreas == b.otherAreas
            && a.options.count == b.options.count
            && zip(a.options, b.options).allSatisfy {
                $0.path.geometry == $1.path.geometry && $0.path.wayIDs == $1.path.wayIDs && $0.path.distanceMeters == $1.path.distanceMeters
                    && $0.path.method == $1.path.method && $0.path.accessWalk == $1.path.accessWalk
            }
    }
}

extension RoadRouteProposal {
    /// A slice of a route-first journey (or the record that its journey had no confident route).
    var isRouteFirst: Bool { requestSignature.hasPrefix(RouteFirstRoads.signaturePrefix) && !isPartial && !requestSignature.contains(":portion:") }
}

/// The stored road areas journeys are navigated over, read when first needed and kept while they are
/// in use: the parsed network of each area, one network over several areas that hold a journey between
/// them, and for each network and mode the index and graph every journey over it shares.
final class RouteFirstNetworks {
    typealias Source = [NetworkDataset]
    private let roadExtents: [(dataset: NetworkDataset, extent: NetworkCoverageExtent)]
    private let maximumDatasetsPerJourney: Int
    /// How many networks over several areas are kept at once, and how many road nodes of single areas.
    private let maximumMerged: Int, maximumHeldNodes: Int, maximumPreparedNodes: Int
    private var networks: [UUID: RoadNetwork] = [:], networkOrder: [UUID] = [], heldNodes = 0
    private var merged: [String: RoadNetwork] = [:]
    private var prepared: [String: RouteFirstMatcher.Prepared] = [:], preparedNodes = 0
    /// The keys of `prepared`, the one used longest ago first: room is made from those, one at a time.
    private var preparedOrder: [String] = []
    private var unreadable = Set<UUID>()
    /// Time spent reading areas and building their indexes and graphs.
    private(set) var prepareSeconds = 0.0
    private(set) var preparedCount = 0
    /// How many of those were of a set of areas and mode built before (the held ones were let go of in between).
    private(set) var preparedAgain = 0
    private var everPrepared = Set<String>()
    private(set) var preparedWipes = 0
    /// How many of the builds took an index and graph built ahead (and how long they waited for it), and how many built it here.
    private(set) var preparedFromAhead = 0, preparedAheadWait = 0.0, preparedHere = 0, preparedHereSeconds = 0.0
    /// Each area set aside as unreadable, with what was thrown: a journey over it then goes without it,
    /// so a read that failed only this once would change what is matched. Logged and counted for that.
    private(set) var unreadableCauses: [String] = []

    init(datasets: [NetworkDataset], maximumDatasetsPerJourney: Int = 3, maximumMerged: Int = RoadHolding.standard.journeyJoinedNetworks,
         maximumHeldNodes: Int = RoadHolding.standard.journeyAreaNodes, maximumPreparedNodes: Int = RoadHolding.standard.journeyPreparedNodes) {
        self.maximumDatasetsPerJourney = maximumDatasetsPerJourney
        self.maximumMerged = max(1, maximumMerged); self.maximumHeldNodes = maximumHeldNodes; self.maximumPreparedNodes = maximumPreparedNodes
        func area(_ extent: NetworkCoverageExtent) -> Double { (extent.north - extent.south) * extent.longitudeSpan }
        roadExtents = datasets.compactMap { dataset -> (dataset: NetworkDataset, extent: NetworkCoverageExtent)? in
            // Ferry crossings only: no road to match.
            guard !dataset.title.hasPrefix(LibrarySession.autoFerriesTitle) else { return nil }
            let extent = dataset.includesTransportWays == true ? dataset.verifiedRoadSubsetMetadata?.extent : dataset.coverageExtentV1
            guard let extent, extent.isUsable else { return nil }
            return (dataset, extent)
        }.sorted {
            // The most detailed area first: most road nodes for its size.
            let a = Double($0.dataset.nodeCount) / max(area($0.extent), 1e-9), b = Double($1.dataset.nodeCount) / max(area($1.extent), 1e-9)
            return a == b ? $0.dataset.id.uuidString < $1.dataset.id.uuidString : a > b
        }
    }

    /// What names the areas that hold any of these positions: a change in them asks for a new matching.
    func catalogDigest(holding coordinates: [GeoCoordinate]) -> String {
        let relevant = roadExtents.filter { entry in coordinates.contains { entry.extent.contains($0) } }
        return RouteFirstRoads.digest(relevant.map { "\($0.dataset.id.uuidString):\($0.dataset.contentDigest):\($0.dataset.includesTransportWays == true)" }.sorted())
    }

    /// The stored areas a journey is navigated over: each single area that holds every firm position
    /// (most detailed first), or else the fewest areas that hold them between them; and last, all the
    /// areas along the way joined, for when a single area holds the ends but not the road between them.
    func offered(for journey: RouteFirstJourney, mode: RouteFirstMode) -> [Source] {
        let firm = journey.firmPoints.map(\.coordinate)
        // Asked again for each of the next journeys at every step: the answer depends only on these
        // positions, the mode and the areas found unreadable, so it is kept until one is found.
        let memoKey = OfferedKey(mode: mode, points: firm.flatMap { [$0.latitude, $0.longitude] })
        if let kept = offeredMemo[memoKey] { return kept }
        let answer = computeOffered(firm: firm, mode: mode)
        offeredMemo[memoKey] = answer
        return answer
    }

    /// Works out side by side what each of these journeys is offered and is not kept yet: the answers
    /// `offered` would work out one at a time, from the same areas and the same unreadable ones.
    func offerAhead(_ asked: [(journey: RouteFirstJourney, mode: RouteFirstMode)]) {
        var missing: [(key: OfferedKey, firm: [GeoCoordinate])] = [], seen = Set<OfferedKey>()
        for (journey, mode) in asked {
            let firm = journey.firmPoints.map(\.coordinate)
            let key = OfferedKey(mode: mode, points: firm.flatMap { [$0.latitude, $0.longitude] })
            guard offeredMemo[key] == nil, seen.insert(key).inserted else { continue }
            missing.append((key, firm))
        }
        guard missing.count > 1, RoutingTuning.workers > 1,
              let answers = try? ParallelWork.orderedMap(missing, observesTask: false, { computeOffered(firm: $0.firm, mode: $0.key.mode) })
        else { return }
        for (entry, answer) in zip(missing, answers) {
            if RoutingTuning.verifies { precondition(answer == computeOffered(firm: entry.firm, mode: entry.key.mode), "offered ahead differs") }
            offeredMemo[entry.key] = answer
        }
    }

    private struct OfferedKey: Hashable { let mode: RouteFirstMode; let points: [Double] }
    private var offeredMemo: [OfferedKey: [Source]] = [:]

    private func computeOffered(firm: [GeoCoordinate], mode: RouteFirstMode) -> [Source] {
        let usable = roadExtents.filter { (mode.transportMode == nil || $0.dataset.includesTransportWays == true) && !unreadable.contains($0.dataset.id) }
        // The road between two positions far apart may cross an area that holds neither: cover the
        // straight line between them as well, a sample every kilometre or so.
        var samples: [GeoCoordinate] = []
        for (a, b) in zip(firm, firm.dropFirst()) {
            samples.append(a)
            let steps = min(400, Int(GeoMath.distance(a, b) / 1_000))
            for step in stride(from: 1, to: max(1, steps), by: 1) {
                if let between = GeoMath.interpolate(a, b, fraction: Double(step) / Double(steps)) { samples.append(between) }
            }
        }
        if let last = firm.last { samples.append(last) }
        // Every recorded position must be inside; a gap in the line between two of them is the network's to answer.
        func holdsEveryFirm(_ sets: [NetworkDataset]) -> Bool {
            !sets.isEmpty && firm.allSatisfy { point in sets.contains { set in roadExtents.contains { $0.dataset.id == set.id && $0.extent.contains(point) } } }
        }
        // Only a long way needs it: a short one lies inside the area that holds its ends.
        let length = zip(firm, firm.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) }
        let along = length > OpenStreetMapAreas.streetHopMeters
            ? usable.filter { entry in samples.contains { entry.extent.contains($0) } }.prefix(16).map(\.dataset) : []
        let joined: [Source] = along.count > 1 && holdsEveryFirm(along) ? [along.sorted { $0.id.uuidString < $1.id.uuidString }] : []
        let single = usable.filter { entry in firm.allSatisfy { entry.extent.contains($0) } }.prefix(maximumDatasetsPerJourney).map { [$0.dataset] }
        if !single.isEmpty { return Array(single) + joined }
        // Of two areas that hold as much of the line still uncovered, the wider one: a narrow band of
        // streets along the line holds it as well, but the road between the areas either side of it
        // seldom keeps to the line, and is cut where it leaves the band.
        var uncovered = Array(samples.indices), chosen: [NetworkDataset] = []
        while !uncovered.isEmpty, chosen.count < 16 {
            var best: (entry: NetworkDataset, covers: Set<Int>, size: Double)?
            for entry in usable where !chosen.contains(where: { $0.id == entry.dataset.id }) {
                let covers = Set(uncovered.filter { entry.extent.contains(samples[$0]) })
                let size = (entry.extent.north - entry.extent.south) * entry.extent.longitudeSpan
                if covers.count > (best?.covers.count ?? 0) || (!covers.isEmpty && covers.count == best?.covers.count && size > best?.size ?? 0) {
                    best = (entry.dataset, covers, size)
                }
            }
            guard let best else { break }
            chosen.append(best.entry); uncovered.removeAll { best.covers.contains($0) }
        }
        guard holdsEveryFirm(chosen) else { return [] }
        let fewest = chosen.sorted { $0.id.uuidString < $1.id.uuidString }
        return [fewest] + joined.filter { $0.map(\.id) != fewest.map(\.id) }
    }

    /// The session's areas for long hops matched over joined areas (`LibrarySession.joinedRoadSnapIndex`):
    /// one joined network at a time, and the single areas of a few regions' main roads.
    static func joinedAreas() -> RouteFirstNetworks { RouteFirstNetworks(datasets: [], maximumMerged: 1, maximumHeldNodes: 750_000) }

    private func key(_ sources: Source) -> String { sources.map(\.id.uuidString).joined(separator: "+") }
    /// The key of these areas' index and graph for a mode, here and among those built ahead.
    func preparedKey(_ sources: Source, _ mode: RouteFirstMode) -> String { key(sources) + ":" + mode.rawValue }
    /// Whether these areas' index and graph for a mode are built here, or could never be.
    func settled(_ sources: Source, _ mode: RouteFirstMode) -> Bool {
        prepared[preparedKey(sources, mode)] != nil || sources.contains { unreadable.contains($0.id) }
    }

    /// Whether this area's graph is held here.
    func holds(_ dataset: NetworkDataset) -> Bool { networks[dataset.id] != nil }

    /// The graph parsed ahead from the same checked bytes (`RoadGraphStore`), when there is one.
    var parsedAhead: (NetworkDataset) -> RoadNetwork? = { _ in nil }
    /// The index and graph of one area for a mode built ahead from that same graph, when there is one.
    var preparedAhead: (NetworkDataset, RouteFirstMode) -> RouteFirstMatcher.Prepared? = { _, _ in nil }
    /// The same, only when it is already built.
    var readyAhead: (NetworkDataset, RouteFirstMode) -> RouteFirstMatcher.Prepared? = { _, _ in nil }
    /// Joined areas' index and graph for a mode built ahead (by `preparedKey`), taken once done.
    var joinedAhead: (String) -> RouteFirstMatcher.Prepared? = { _ in nil }
    /// The same, only when it is already built, and left where it is.
    var joinedReady: (String) -> RouteFirstMatcher.Prepared? = { _ in nil }

    /// The index and graph of these areas for a mode when they are at hand already, built here or
    /// ahead: nothing is read, parsed or marked unreadable.
    func held(_ sources: Source, _ mode: RouteFirstMode) -> RouteFirstMatcher.Prepared? {
        if let held = prepared[preparedKey(sources, mode)] { return held }
        guard sources.allSatisfy({ !unreadable.contains($0.id) }) else { return nil }
        return sources.count == 1 ? readyAhead(sources[0], mode) ?? joinedReady(preparedKey(sources, mode)) : joinedReady(preparedKey(sources, mode))
    }

    /// `verified` tells whether an area's bytes were checked against its digest since the library last changed.
    private func graph(_ dataset: NetworkDataset, bytes: (NetworkDataset) throws -> Data, verified: (NetworkDataset) -> Bool,
                       loaded: (NetworkDataset, RoadNetwork) -> Void) throws -> RoadNetwork {
        if let held = networks[dataset.id] { touch([dataset]); return held }
        let parsed: RoadNetwork
        // Bytes checked when they were parsed ahead (and the library unchanged since) are not read again.
        if verified(dataset), let ahead = parsedAhead(dataset) { parsed = ahead } else {
            let data = try bytes(dataset)
            parsed = try parsedAhead(dataset) ?? OSMNetworkParser.parse(data, includeTransportWays: dataset.includesTransportWays ?? false)
        }
        loaded(dataset, parsed)
        adopt(dataset, parsed)
        return parsed
    }

    /// The graph of one area held here, without reading anything.
    func held(_ dataset: NetworkDataset) -> RoadNetwork? { networks[dataset.id] }

    /// Marks these areas' graphs as just used: room is made from those used longest ago, so an area the
    /// journeys keep coming back to is not let go of (with the indexes built from it) only to be parsed again.
    private func touch(_ sources: Source) {
        for dataset in sources where networks[dataset.id] != nil && networkOrder.last != dataset.id {
            networkOrder.removeAll { $0 == dataset.id }; networkOrder.append(dataset.id)
        }
    }

    /// Keeps a graph parsed elsewhere from the same checked bytes, as if it had been parsed here.
    func adopt(_ dataset: NetworkDataset, _ parsed: RoadNetwork) {
        guard networks[dataset.id] == nil else { return }
        networks[dataset.id] = parsed; networkOrder.append(dataset.id); heldNodes += parsed.nodes.count
        // What is let go of is freed on another thread: a large graph takes a while to free.
        var doomed: [Any] = []
        defer { Doomed.free(&doomed) }
        while heldNodes > maximumHeldNodes, networkOrder.count > 1 {
            let dropped = networkOrder.removeFirst()
            heldNodes -= networks[dropped]?.nodes.count ?? 0
            if let graph = networks.removeValue(forKey: dropped) { doomed.append(graph) }
            for entry in prepared where entry.key.contains(dropped.uuidString) {
                preparedNodes -= entry.value.nodeCount
                preparedOrder.removeAll { $0 == entry.key }
                if let gone = prepared.removeValue(forKey: entry.key) { doomed.append(gone) }
            }
            for entry in merged where entry.key.contains(dropped.uuidString) {
                if let gone = merged.removeValue(forKey: entry.key) { doomed.append(gone) }
            }
        }
    }

    /// The graphs of the areas not held here, read in the order `graph` reads them and parsed side by
    /// side: each is what `graph` would take or parse from the same bytes. Reading stops at the first
    /// area whose bytes cannot be read, which `graph` then meets itself in its turn; a parse that fails
    /// is thrown in its turn too.
    private func parsedSideBySide(_ missing: [NetworkDataset], bytes: (NetworkDataset) throws -> Data,
                                  verified: (NetworkDataset) -> Bool) -> [UUID: Result<RoadNetwork, any Error>] {
        guard missing.count > 1, RoutingTuning.workers > 1 else { return [:] }
        var early: [UUID: Result<RoadNetwork, any Error>] = [:], unparsed: [(dataset: NetworkDataset, data: Data)] = []
        for dataset in missing {
            if verified(dataset), let ahead = parsedAhead(dataset) { early[dataset.id] = .success(ahead); continue }
            guard let data = try? bytes(dataset) else { break }
            if let ahead = parsedAhead(dataset) { early[dataset.id] = .success(ahead) } else { unparsed.append((dataset, data)) }
        }
        let parsed = (try? ParallelWork.orderedMap(unparsed, observesTask: false) { entry in
            Result { try OSMNetworkParser.parse(entry.data, includeTransportWays: entry.dataset.includesTransportWays ?? false) }
        }) ?? []
        for (entry, result) in zip(unparsed, parsed) { early[entry.dataset.id] = result }
        return early
    }

    /// One network over several stored areas: OSM ids are shared, so the areas join where they overlap.
    func network(_ sources: Source, bytes: (NetworkDataset) throws -> Data, verified: (NetworkDataset) -> Bool = { _ in false },
                 loaded: (NetworkDataset, RoadNetwork) -> Void = { _, _ in }) throws -> RoadNetwork {
        if sources.count == 1 { return try graph(sources[0], bytes: bytes, verified: verified, loaded: loaded) }
        let key = key(sources)
        if let held = merged[key] { touch(sources); return held }
        let early = parsedSideBySide(sources.filter { networks[$0.id] == nil }, bytes: bytes, verified: verified)
        // Every part is taken before any is joined: keeping one may let go of another held here.
        let joined = Self.join(try sources.map { source in
            guard networks[source.id] == nil, let parsed = early[source.id] else { return try graph(source, bytes: bytes, verified: verified, loaded: loaded) }
            let graph = try parsed.get()
            loaded(source, graph)
            adopt(source, graph)
            return graph
        })
        if merged.count >= maximumMerged { var doomed: [Any] = [merged]; merged = [:]; Doomed.free(&doomed) }
        merged[key] = joined
        return joined
    }

    /// The graphs of several stored areas as one network, in the order given: a node is the first
    /// area's, a way the area's that holds most of it, and the areas join where they share OSM ids.
    /// The nodes are joined on a helper thread while this one joins the ways and restrictions: neither
    /// looks at the other, and each is joined in the same order as one loop over the parts would.
    /// Below `parallelFrom` nodes, or at `width` 1, the nodes are joined here first, in turn.
    static func join(_ parts: [RoadNetwork], width: Int = RoutingTuning.workers, parallelFrom: Int = 50_000) -> RoadNetwork {
        let size = parts.reduce(0) { $0 + $1.nodes.count }
        let joinedNodes = ParallelWork.started(width: size >= parallelFrom ? width : 1) { () -> [Int64: NetworkNode] in
            var nodes: [Int64: NetworkNode] = [:]
            nodes.reserveCapacity(size)
            for part in parts { nodes.merge(part.nodes) { first, _ in first } }
            return nodes
        }
        var ways: [Int64: NetworkWay] = [:], restrictions: [Int64: NetworkRelation] = [:]
        ways.reserveCapacity(parts.reduce(0) { $0 + $1.ways.count })
        for part in parts {
            for way in part.ways where (ways[way.id]?.nodeIDs.count ?? 0) < way.nodeIDs.count { ways[way.id] = way }
            for relation in part.restrictions { restrictions[relation.id] = relation }
        }
        let sortedWays = ways.keys.sorted().compactMap { ways[$0] }
        ParallelWork.releaseAway(consume ways)
        return RoadNetwork(nodes: joinedNodes.join(), ways: sortedWays,
            restrictions: restrictions.keys.sorted().compactMap { restrictions[$0] }, warnings: [])
    }

    /// The index and graph of these areas for a mode, built once and shared by every journey over
    /// them. Nil when an area cannot be read: it is not offered again, and the journey goes without it.
    func prepared(_ sources: Source, _ mode: RouteFirstMode, bytes: (NetworkDataset) throws -> Data, verified: (NetworkDataset) -> Bool = { _ in false },
                  loaded: (NetworkDataset, RoadNetwork) -> Void = { _, _ in }) throws -> RouteFirstMatcher.Prepared? {
        let key = preparedKey(sources, mode)
        if let held = prepared[key] {
            touch(sources)
            if preparedOrder.last != key { preparedOrder.removeAll { $0 == key }; preparedOrder.append(key) }
            return held
        }
        guard sources.allSatisfy({ !unreadable.contains($0.id) }) else { return nil }
        let started = Date()
        defer { prepareSeconds += Date().timeIntervalSince(started) }
        let built: RouteFirstMatcher.Prepared
        // Taken before the area's graph is (taking the graph lets go of what was built ahead from it).
        // One area is built ahead with its parse, or from its graph once parsed (as joined areas are).
        let aheadAsked = Date()
        let ahead = sources.count == 1 ? preparedAhead(sources[0], mode) ?? joinedAhead(key) : joinedAhead(key)
        if ahead != nil { preparedFromAhead += 1; preparedAheadWait += Date().timeIntervalSince(aheadAsked) }
        // The parts this call had or got. Not what is still held when it fails: taking a later part of a
        // join may let go of an earlier one to make room, and that one was read all the same.
        var obtained = Set(sources.lazy.filter { self.networks[$0.id] != nil }.map(\.id))
        func got(_ source: NetworkDataset, _ graph: RoadNetwork) { obtained.insert(source.id); loaded(source, graph) }
        do {
            if let ahead, sources.count > 1 {
                // Joined ahead from these same parts in this order: each part is still read, checked and
                // kept here as if it had been joined here, only the join and index are not redone.
                for source in sources { _ = try graph(source, bytes: bytes, verified: verified, loaded: got) }
                built = ahead
            } else {
                let graph = try network(sources, bytes: bytes, verified: verified, loaded: got)
                let hereStarted = Date()
                built = try ahead ?? RouteFirstMatcher.prepare(network: graph, mode: mode)
                if ahead == nil { preparedHere += 1; preparedHereSeconds += Date().timeIntervalSince(hereStarted) }
            }
        }
        catch is CancellationError { throw CancellationError() }
        catch {
            // Bytes that are gone or do not parse, or an area too large to index: the same every time,
            // and the same however many road nodes are held at once. The parts are taken in order, so
            // the first one this call did not get is the one that could not be read; those after it
            // were not tried, and whether they are still held from an earlier journey says nothing.
            if let failed = sources.first(where: { !obtained.contains($0.id) }) { unreadable.insert(failed.id) }
            else { unreadable.formUnion(sources.map(\.id)) }
            let cause = "\(sources.count) area(s), \(mode): \(String(reflecting: error))"
            unreadableCauses.append(cause)
            Logger(subsystem: AppIdentity.logSubsystem, category: "routing").error("Road area set aside as unreadable: \(cause, privacy: .public)")
            offeredMemo.removeAll()
            return nil
        }
        // Graphs are the heavy part: keep no more than a large area's worth at once.
        // Room is made from the area sets used longest ago, one at a time: all of them were let go of at once, and
        // the journeys that came back to one a little later built it again.
        var doomed: [Any] = []
        while !preparedOrder.isEmpty, prepared.count >= 24 || preparedNodes + built.nodeCount > maximumPreparedNodes {
            let oldest = preparedOrder.removeFirst()
            if let gone = prepared.removeValue(forKey: oldest) { preparedNodes -= gone.nodeCount; doomed.append(gone) }
            preparedWipes += 1
        }
        Doomed.free(&doomed)
        if !everPrepared.insert(key).inserted { preparedAgain += 1 }
        prepared[key] = built; preparedOrder.append(key); preparedNodes += built.nodeCount; preparedCount += 1
        return built
    }
}

extension RouteFirstMatcher.Prepared {
    var nodeCount: Int { index.indexedNetwork.nodes.count }
}

/// What a trip's journeys are planned from, besides its analysis.
struct RouteFirstTripInputs: Sendable {
    /// Positions of photos the owner trusts as recorded: never weak, and hard via points.
    let owners: Set<UUID>
    let conveyance: Set<UUID>
    /// The photos' scenes that bear on the mode, in time order (empty unless the parameters order modes by them).
    var scenes: [RouteFirstScene] = []
    let hints: [RouteFirstModeHint]
    let digest: String
}

/// One trip's route-first matching under way: the plan, the journeys taken so far and the road graphs
/// they share. Kept by the library session between the short steps it is advanced in.
final class RouteFirstRun {
    let ticket: RouteFirstRoadTicket
    let revisionID: UUID
    let analysis: TripAnalysis
    let observations: [UUID: TrackObservation]
    let parameters: RouteFirstParameters
    let plan: RouteFirstPlan
    let inputs: RouteFirstTripInputs
    let signature: String
    let networks: RouteFirstNetworks
    var driver: RouteFirstDriver<[NetworkDataset]>
    let began = Date()
    /// Tests only (`LibrarySession.routeFirstWaitsForQueuedAhead`): a match still queued ahead is waited for.
    var waitsForQueued = false

    init(ticket: RouteFirstRoadTicket, revisionID: UUID, analysis: TripAnalysis, observations: [UUID: TrackObservation],
         parameters: RouteFirstParameters, plan: RouteFirstPlan, inputs: RouteFirstTripInputs, signature: String,
         networks: RouteFirstNetworks, splitsAtGaps: Bool) {
        self.ticket = ticket; self.revisionID = revisionID; self.analysis = analysis; self.observations = observations
        self.parameters = parameters; self.plan = plan; self.inputs = inputs; self.signature = signature; self.networks = networks
        driver = RouteFirstDriver(plan.journeys, parameters: parameters, splitsAtGaps: splitsAtGaps)
    }

    /// Takes the next journey. `bytes` reads an area's stored bytes; `loaded` is told of each area parsed.
    func step(bytes: (NetworkDataset) throws -> Data, verified: (NetworkDataset) -> Bool = { _ in false },
              loaded: (NetworkDataset, RoadNetwork) -> Void = { _, _ in }) throws {
        let networks = networks, parameters = parameters
        try driver.step(offered: { networks.offered(for: $0, mode: $1) },
            prepared: {
                let began = DispatchTime.now().uptimeNanoseconds
                defer { RouteFirstTiming.addPrepared(DispatchTime.now().uptimeNanoseconds - began) }
                return try networks.prepared($0, $1, bytes: bytes, verified: verified, loaded: loaded)
            },
            matchedAhead: { journey, source, start in
                let began = DispatchTime.now().uptimeNanoseconds
                defer { RouteFirstTiming.addAhead(DispatchTime.now().uptimeNanoseconds - began) }
                let taken = self.takeAhead(AheadKey(journey: journey.id, mode: journey.mode, roads: source.map(\.id)), start: start)
                // Under verification a match worked out ahead must be the one the driver would work out itself.
                if RoutingTuning.verifies, let taken, let roads = networks.held(source, journey.mode),
                   let plain = try? RouteFirstMatcher.match(journey, prepared: roads, parameters: parameters, fixedStart: start) {
                    precondition(plain.mode == taken.mode && plain.failure == taken.failure
                        && plain.route?.geometry == taken.route?.geometry && plain.route?.wayIDs == taken.route?.wayIDs
                        && plain.evidence == taken.evidence && plain.pivots == taken.pivots && plain.refusedForShape == taken.refusedForShape
                        && plain.placements.count == taken.placements.count
                        && plain.reachable?.first == taken.reachable?.first && plain.reachable?.last == taken.reachable?.last
                        && plain.brokenLeg?.first == taken.brokenLeg?.first && plain.brokenLeg?.last == taken.brokenLeg?.last,
                        "route-first match ahead differs")
                }
                return taken
            })
    }

    /// Matches worked out ahead, by the journey, its mode and the roads, with the fixed start each was
    /// worked out from. One is taken only for exactly those inputs, so the driver's result is the one
    /// it would have worked out itself. They are matched on helper threads while the driver takes the
    /// journeys before them; the driver waits only for one already being matched, and matches one
    /// still queued itself.
    struct AheadKey: Hashable { let journey: Int; let mode: RouteFirstMode; let roads: [UUID] }
    private final class Ahead: @unchecked Sendable {
        enum Entry { case queued(GeoCoordinate?), working(GeoCoordinate?), done(GeoCoordinate?, RouteFirstResult) }
        let lock = NSCondition()
        var entries: [AheadKey: Entry] = [:]
        /// The journeys still to take, as of the last `matchAhead`: no other is queued from a guessed start.
        var pending = Set<Int>()
        var taken = 0
        let cancelled = CancelFlag()
        var queue: OperationQueue?
        /// The next journeys as of the last `matchAhead`, by id: a match done ahead finds the journey
        /// after its own here. Replaced at each step, so what an earlier step held is let go of.
        var links: [Int: Link] = [:]
        /// The operation of each entry still queued, cancelled when its entry is let go of before it runs:
        /// it is not run, and lets go of the roads it holds once the queue reaches it.
        var operations: [AheadKey: Operation] = [:]

        /// Whether an entry is there, or on its way, for these inputs. Called under the lock.
        func holds(_ key: AheadKey, from start: GeoCoordinate?) -> Bool {
            switch entries[key] {
            case .queued(let from)?, .working(let from)?, .done(let from, _)?: return from == start
            case nil: return false
            }
        }
    }
    private let ahead = Ahead()
    func waitingForQueued(_ waits: Bool) -> RouteFirstRun { waitsForQueued = waits; return self }
    var aheadTaken: Int { ahead.lock.lock(); defer { ahead.lock.unlock() }; return ahead.taken }

    private func takeAhead(_ key: AheadKey, start: GeoCoordinate?) -> RouteFirstResult? {
        let ahead = ahead
        ahead.lock.lock(); defer { ahead.lock.unlock() }
        while true {
            switch ahead.entries[key] {
            case .working(let from)? where from == start: ahead.lock.wait()
            case .done(let from, let result)? where from == start: ahead.entries[key] = nil; ahead.taken += 1; return result
            case .queued(let from)? where from == start && waitsForQueued: ahead.lock.wait()
            // Not begun yet: the driver matches it now rather than wait behind the matches queued before it.
            case .queued(let from)? where from == start:
                ahead.entries[key] = nil
                ahead.operations.removeValue(forKey: key)?.cancel()
                return nil
            default: return nil
            }
        }
    }

    /// One of the next journeys, as matching ahead sees it: each mode and roads it may be matched over
    /// that are at hand, and the id of the next journey when that one starts at the photo this one ends
    /// at. Links do not hold one another: only the last step's (`Ahead.links`) and the operations queued
    /// for one candidate each hold roads.
    private final class Link: @unchecked Sendable {
        struct Candidate { let key: AheadKey; let travelled: RouteFirstJourney; let prepared: RouteFirstMatcher.Prepared }
        /// Its own mode over the most detailed roads offered: the result the driver keeps when it is confident.
        let first: AheadKey?
        let candidates: [Candidate]
        let next: Int?
        init(first: AheadKey?, candidates: [Candidate], next: Int?) { self.first = first; self.candidates = candidates; self.next = next }
    }

    /// Queues the matches of a link's journey from `start`. A start the driver has placed (`guessed`
    /// false) replaces an entry from another start. A guessed one (where the journey before ends when
    /// the driver keeps its result worked out ahead) queues the first candidate alone, only into an
    /// empty slot and only while the journey is still to take. When the first candidate comes out
    /// confident, the next journey of the link is queued from where its route ends. Returns how many
    /// were queued, at most `limit`.
    private static func enqueue(_ link: Link, from start: GeoCoordinate?, guessed: Bool, priority: Operation.QueuePriority,
                                ahead: Ahead, queue: OperationQueue, parameters: RouteFirstParameters, limit: Int = .max) -> Int {
        var started = 0
        for candidate in link.candidates where started < limit && (!guessed || candidate.key == link.first) {
            let key = candidate.key
            let operation = BlockOperation {
                ahead.lock.lock()
                // Taken by the driver meanwhile, or queued again for other inputs: nothing to do here.
                guard case .queued(let from)? = ahead.entries[key], from == start, !ahead.cancelled.isSet else { ahead.lock.unlock(); return }
                ahead.entries[key] = .working(start)
                ahead.operations[key] = nil
                ahead.lock.unlock()
                // One thread each: the queue already runs as many matches as there are workers.
                let result = try? RouteFirstMatcher.match(candidate.travelled, prepared: candidate.prepared, parameters: parameters, fixedStart: start,
                    fixedEnd: nil, settingAside: parameters.setsAsideUnreachableFixes, width: 1)
                ahead.lock.lock()
                // Only the entry this operation was started for: a later one for other inputs stands.
                if case .working(let from)? = ahead.entries[key], from == start { ahead.entries[key] = result.map { .done(start, $0) } ?? nil }
                ahead.lock.broadcast()
                // The journey after this one, as the last step sees it (an earlier step's links are let go of).
                let next = ahead.links[key.journey].flatMap { $0.first == key ? $0.next : nil }.flatMap { ahead.links[$0] }
                ahead.lock.unlock()
                // Where the driver starts the next journey when it keeps this result (`RouteFirstDriver.step`).
                if let next, let result, result.isConfident, result.reachable == nil, result.brokenLeg == nil,
                   let end = result.route?.geometry.last {
                    _ = enqueue(next, from: end, guessed: true, priority: .low, ahead: ahead, queue: queue, parameters: parameters)
                }
            }
            operation.queuePriority = priority
            ahead.lock.lock()
            if ahead.cancelled.isSet { ahead.lock.unlock(); return started }
            if ahead.holds(key, from: start) || (guessed && (ahead.entries[key] != nil || !ahead.pending.contains(key.journey))) {
                ahead.lock.unlock(); continue
            }
            ahead.entries[key] = .queued(start)
            // One queued for other inputs is not run.
            let replaced = ahead.operations.updateValue(operation, forKey: key)
            ahead.lock.unlock()
            replaced?.cancel()
            // Not left in this thread's autorelease pool: a finished match would keep its roads there.
            autoreleasepool { queue.addOperation(operation) }
            started += 1
        }
        return started
    }

    /// Starts matching the next journeys on `workers` threads, in each of their modes over each of the
    /// roads they are offered whose index and graph are at hand, from the start each would be navigated
    /// from now. A journey that starts where the one before it ends is matched once that one is, from
    /// where its route ends when it is confident there: a guess, taken only when the driver gives the
    /// journey exactly that start. Any other journey that one before it in the window passes through
    /// is left for its turn, and so are roads not at hand. Works only when two or more matches can run
    /// at once; returns without waiting for them.
    func matchAhead(workers: Int) {
        guard workers > 1, !driver.isFinished else { return }
        let ahead = ahead
        let upcoming = driver.upcoming
        let pending = Set(upcoming.map(\.id))
        ahead.lock.lock()
        // What is let go of here (matches of journeys taken, the last step's links) is freed elsewhere,
        // outside the lock the matches take.
        let earlierEntries = ahead.entries
        ahead.entries = earlierEntries.filter { pending.contains($0.key.journey) }
        ahead.pending = pending
        // Those queued for journeys already taken are not run.
        var dropped: [Operation] = []
        for (key, operation) in ahead.operations where ahead.entries[key] == nil { dropped.append(operation); ahead.operations[key] = nil }
        ahead.lock.unlock()
        for operation in dropped { operation.cancel() }
        ParallelWork.releaseAway(consume earlierEntries)
        ParallelWork.releaseAway(consume dropped)
        let queue = ahead.queue ?? { let made = OperationQueue(); made.name = "journey.routing.matches"
            made.qualityOfService = .userInitiated; made.maxConcurrentOperationCount = workers; ahead.queue = made; return made }()
        // Every link is made, and joined to the next, before any match is queued: the matches read them.
        let window = Array(upcoming.prefix(workers * 4))
        var links: [Link] = []
        for (index, journey) in window.enumerated() {
            var candidates: [Link.Candidate] = [], first: AheadKey?
            for mode in [journey.mode] + (journey.alternateMode.map { [$0] } ?? []) {
                let travelled = journey.travelled(by: mode)
                for (rank, roads) in networks.offered(for: travelled, mode: mode).enumerated() {
                    let key = AheadKey(journey: journey.id, mode: mode, roads: roads.map(\.id))
                    if mode == journey.mode, rank == 0 { first = key }
                    guard let prepared = networks.held(roads, mode) else { continue }
                    candidates.append(.init(key: key, travelled: travelled, prepared: prepared))
                }
            }
            let joins = index + 1 < window.count && window[index + 1].start.observation.id == journey.end.observation.id
            links.append(Link(first: first, candidates: candidates, next: joins ? window[index + 1].id : nil))
        }
        ahead.lock.lock()
        let earlierLinks = ahead.links
        ahead.links = Dictionary(zip(window.map(\.id), links), uniquingKeysWith: { first, _ in first })
        ahead.lock.unlock()
        ParallelWork.releaseAway(consume earlierLinks)
        var passed = Set<UUID>()
        var started = 0
        let parameters = parameters
        for (journey, link) in zip(window, links) where started < workers * 2 {
            defer { passed.formUnion(journey.points.map(\.id)) }
            guard !passed.contains(journey.start.observation.id) else { continue }
            started += Self.enqueue(link, from: driver.placedStart(of: journey), guessed: false,
                priority: journey.id == window.first?.id ? .veryHigh : .normal,
                ahead: ahead, queue: queue, parameters: parameters, limit: workers * 2 - started)
        }
    }

    /// Lets go of matches not yet started: the run is over.
    func stopAhead() {
        ahead.cancelled.set()
        ahead.lock.lock()
        let links = ahead.links, operations = ahead.operations
        ahead.links = [:]; ahead.operations = [:]
        ahead.lock.unlock()
        ahead.queue?.cancelAllOperations()
        ParallelWork.releaseAway(consume links)
        ParallelWork.releaseAway(consume operations)
    }

    /// The slice of its journey's confident route for one movement, with the journey's result. `last` is
    /// the journey the movement ends in: another one when a cut falls inside the movement.
    func piece(for movement: MovementCandidate, startingAt earlier: Double? = nil)
        -> (journey: RouteFirstJourney, result: RouteFirstResult?, piece: RouteFirstPiece?, last: RouteFirstJourney, evidence: RouteFirstResult.Evidence?)? {
        guard let first = movement.pointIDs.first.flatMap({ observations[$0] }),
              let held = driver.slice(of: movement, firstPoint: first, startingAt: earlier) else { return nil }
        return (held.first, driver.results[held.first.id], held.piece, held.last, held.evidence)
    }
}

/// Names one matching begun with `beginRouteFirstRoads`.
public struct RouteFirstRoadTicket: Equatable, Sendable {
    public let id: UUID
    public let tripID: UUID
    /// The roads saved for these inputs are already the ones this matching would save: nothing to do.
    public let isCurrent: Bool
}

public struct RouteFirstRoadSummary: Codable, Equatable, Sendable {
    /// Nothing was matched: the saved roads already answer these inputs and these areas.
    public var alreadyCurrent = false
    /// The trip changed while it was matched: nothing was saved, and the next computation matches it again.
    public var abandoned = false
    public var plannedJourneys = 0
    public var journeys = 0
    public var confidentJourneys = 0
    public var anchorsOnlyJourneys = 0
    /// Movements inside a journey, those given a slice of a confident route, and those whose journey
    /// has none (or whose slice cannot be saved as a road).
    public var movementsInJourneys = 0
    public var pieces = 0
    public var unrouted = 0
    public var pieceMeters = 0.0
    /// Rows written by this run; unchanged rows of an earlier run are left as they are.
    public var rowsWritten = 0
    /// Photos given an inferred place on their route, and of those the ones placed by their time.
    public var photosPlaced = 0
    public var photosPlacedByTime = 0
    public var matches = 0
    public var matchSeconds = 0.0
    public var prepareSeconds = 0.0
    public var preparedGraphs = 0
    /// What was thrown for each area set aside as unreadable (`RouteFirstNetworks.unreadableCauses`).
    public var unreadableAreas: [String] = []
    /// What threw, and what was left unbuilt, of the areas built ahead during this run
    /// (`RoadGraphStore.takeNotes`); the session built those itself.
    public var aheadFailures: [String] = []
    public var aheadSkipped = 0
    public var wallSeconds = 0.0
}

public struct RouteFirstRoadProgress: Equatable, Sendable {
    public let done: Int
    public let total: Int
    /// Set once the matching is finished and its roads are saved.
    public let summary: RouteFirstRoadSummary?
}

extension LibrarySession {
    // MARK: Inputs

    /// `airports` names the airports the trip's flights were told by (`FlightAirports.digest`): which moves
    /// are flights, and so never a road slice, follows them and `TaxiHops.airportFlightRules`.
    static func routeFirstInputsDigest(analysis: TripAnalysis, owners: Set<UUID>, acceptedModes: [UUID: TravelMode],
                                       conveyance: Set<UUID>, scenes: [RouteFirstScene] = [], parameters: RouteFirstParameters, airports: String = "") throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var parts = [RouteFirstRoads.version, NetworkAccess.nodeRulesVersion, String(RouteFirstRoads.slicingVersion),
            TaxiHops.airportFlightRules, airports, analysis.id.uuidString, analysis.inputSignature,
            String(decoding: try encoder.encode(parameters), as: UTF8.self),
            owners.map(\.uuidString).sorted().joined(separator: ","),
            acceptedModes.map { "\($0.key.uuidString)=\($0.value.rawValue)" }.sorted().joined(separator: ","),
            parameters.usesConveyanceScenes ? conveyance.map(\.uuidString).sorted().joined(separator: ",") : ""]
        // Scenes are read only when the parameters order modes by them; then a new reading is a new input.
        if !scenes.isEmpty { parts.append(scenes.map { "\($0.time.timeIntervalSinceReferenceDate)=\($0.kind.rawValue)" }.joined(separator: ",")) }
        return RouteFirstRoads.digest(parts)
    }

    /// Positions of the trip whose photo the owner trusts where it was recorded: never weak, and passed through.
    func routeFirstOwnerPositions(workspace: TripWorkspace) throws -> Set<UUID> {
        let trusted = try trustedRecordedPhotoIDs(tripID: workspace.revision.trip.id)
        return Set(workspace.observations.filter { $0.recallPhotoID.map(trusted.contains) == true }.map(\.id))
    }

    /// The trip's road plan over `workspace`: the modes the owner accepted (unless `acceptedModes` gives
    /// them), the trip's airports, and its walks read as route-first reads them, with the positions the
    /// owner trusts and `parameters`. Outside a route-first run those are the defaults, as the app's are.
    func recallRoadRoutingPlan(workspace: TripWorkspace, acceptedModes: [UUID: TravelMode]? = nil, aircraftOnGround: [Date] = [],
                               parameters: RouteFirstParameters = .init()) throws -> RecallRoadRoutingPlan {
        try RecallRoadRoutingPlan(workspace: workspace, acceptedModes: acceptedModes ?? acceptedRecallMovementModes(workspace: workspace),
            aircraftOnGround: aircraftOnGround, airports: flightAirports(tripID: workspace.revision.trip.id),
            routeFirst: parameters, ownerPositions: routeFirstOwnerPositions(workspace: workspace))
    }

    func routeFirstInputs(workspace: TripWorkspace, analysis: TripAnalysis, parameters: RouteFirstParameters) throws -> RouteFirstTripInputs {
        let owners = try routeFirstOwnerPositions(workspace: workspace)
        var conveyance = Set<UUID>()
        // What a photo shows is read only when the parameters use it (they do not by default).
        let scenes = parameters.usesConveyanceScenes || parameters.ordersModesByScenes ? try photoScenes() : [:]
        for point in workspace.observations {
            guard let photo = point.recallPhotoID else { continue }
            // Inside a conveyance as the mode rules read it: a train seat or a cabin is read on platforms
            // and at gates as often as on the move, and would reject a real stop at a station.
            if parameters.usesConveyanceScenes, let setting = scenes[photo],
               RouteFirstScene(time: point.timestamp, setting: setting)?.kind == .insideVehicle { conveyance.insert(point.id) }
        }
        var seen: [RouteFirstScene] = []
        for photo in workspace.photos where parameters.ordersModesByScenes {
            guard let time = photo.time, let setting = scenes[photo.id], let scene = RouteFirstScene(time: time, setting: setting) else { continue }
            seen.append(scene)
        }
        seen.sort { $0.time == $1.time ? $0.kind.rawValue < $1.kind.rawValue : $0.time < $1.time }
        let accepted = try acceptedRecallMovementModes(workspace: workspace)
        let hints = analysis.movements.compactMap { movement -> RouteFirstModeHint? in
            guard let mode = accepted[movement.id], movement.end > movement.start else { return nil }
            return RouteFirstModeHint(interval: DateInterval(start: movement.start, end: movement.end), mode: mode)
        }
        return RouteFirstTripInputs(owners: owners, conveyance: conveyance, scenes: seen, hints: hints,
            digest: try Self.routeFirstInputsDigest(analysis: analysis, owners: owners, acceptedModes: accepted, conveyance: conveyance,
                scenes: seen, parameters: parameters, airports: try flightAirports(tripID: workspace.revision.trip.id)?.digest ?? ""))
    }

    /// Plans a trip's journeys over its current analysis and readies them for matching. Reads only.
    func makeRouteFirstRun(workspace: TripWorkspace, analysis: TripAnalysis, parameters: RouteFirstParameters = .init(),
                           splitsAtGaps: Bool = true, maximumDatasetsPerJourney: Int = 3) throws -> RouteFirstRun {
        let inputs = try routeFirstInputs(workspace: workspace, analysis: analysis, parameters: parameters)
        let plan = RouteFirstJourneys.plan(observations: workspace.observations, visits: analysis.visits, ownerPositions: inputs.owners,
            conveyance: inputs.conveyance, scenes: inputs.scenes, modeHints: inputs.hints,
            devices: parameters.setsAsideUnreachableFixes ? try photoDevices(of: workspace.observations) : [:], parameters: parameters)
        let networks = RouteFirstNetworks(datasets: try networkDatasets(), maximumDatasetsPerJourney: maximumDatasetsPerJourney,
            maximumMerged: roadHolding.journeyJoinedNetworks, maximumHeldNodes: roadHolding.journeyAreaNodes,
            maximumPreparedNodes: roadHolding.journeyPreparedNodes)
        let catalog = networks.catalogDigest(holding: workspace.observations.filter { $0.origin != .timelineDerived }.map(\.coordinate))
        return RouteFirstRun(ticket: .init(id: UUID(), tripID: workspace.revision.trip.id, isCurrent: false), revisionID: workspace.revision.id,
            analysis: analysis, observations: Dictionary(workspace.observations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            parameters: parameters, plan: plan, inputs: inputs, signature: RouteFirstRoads.signature(inputs: inputs.digest, catalog: catalog),
            networks: networks, splitsAtGaps: splitsAtGaps).waitingForQueued(routeFirstWaitsForQueuedAhead)
    }

    /// The device of each photo position, by position: which positions one device alone recorded
    /// (`RouteFirstJourneys.lonePositions`). A device is a camera model within one photo folder, so a
    /// companion's folder of the same model is another device. Read with one query, the two fields only.
    func photoDevices(of observations: [TrackObservation]) throws -> [UUID: String] {
        var photos: [UUID: [UUID]] = [:]
        for point in observations where point.origin == .photoGPS {
            if let photo = point.recallPhotoID { photos[photo, default: []].append(point.id) }
        }
        guard !photos.isEmpty else { return [:] }
        var devices: [UUID: String] = [:]
        try database.forEachTextRow("""
            SELECT id, json_extract(CAST(payload AS TEXT),'$.metadata.camera'), json_extract(CAST(payload AS TEXT),'$.sourceID')
            FROM photos WHERE json_valid(CAST(payload AS TEXT))
            """) { row in
            guard row.count == 3, let text = row[0], let id = UUID(uuidString: text), let points = photos[id],
                  let camera = row[1], !camera.isEmpty, let folder = row[2], !folder.isEmpty else { return }
            for point in points { devices[point] = folder + "/" + camera }
        }
        return devices
    }

    // MARK: Computing

    /// Begins the route-first matching of a trip's current analysis: plans its journeys over the whole
    /// trip and keeps them for `advanceRouteFirstRoads`. Nil when there is no current analysis to match.
    /// A matching begun earlier and not finished is dropped.
    public func beginRouteFirstRoads(tripID: UUID, parameters: RouteFirstParameters = .init()) throws -> RouteFirstRoadTicket? {
        dropRouteFirstRun()
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale, !workspace.isHistorical else { return nil }
        let run = try makeRouteFirstRun(workspace: workspace, analysis: analysis, parameters: parameters)
        // The newest saved slice names the inputs and areas of the run that saved it.
        let newest = try routingSnapshot(tripID: tripID, analysisID: analysis.id).proposals.last {
            $0.isRouteFirst && $0.tripID == tripID && $0.analysisID == analysis.id && $0.analysisSignature == analysis.inputSignature
        }
        // TRAILBACK_ROUTE_FIRST_AGAIN=1 (measuring only): match the journeys again although the saved ones are current.
        if newest?.requestSignature == run.signature, ProcessInfo.processInfo.environment["TRAILBACK_ROUTE_FIRST_AGAIN"] != "1" {
            return .init(id: run.ticket.id, tripID: tripID, isCurrent: true)
        }
        routeFirstRun = run
        _ = roadGraphs.takeNotes()
        releaseHopRoadCaches()
        return run.ticket
    }

    /// Lets go of the areas the hop-by-hop matching kept for its next hop: the last area with its snap
    /// indexes, and the joined areas of long hops with theirs. Journeys are matched over graphs of the
    /// run's own, so these would only sit beside them until the run ends; a hop matched later reads its
    /// area again, as it does after any other area was used in between. The areas parsed ahead for the
    /// hops go with them: the store keeps the last one the session took (with its indexes and their
    /// routing graphs) until the next hop's area replaces it, and no next hop comes.
    func releaseHopRoadCaches() {
        roadGraphs.releaseAreas()
        var doomed: [Any] = [joinedRoadAreas, joinedRoadCache]
        if let networkCache { doomed.append(networkCache) }
        if let networkSnapCache { doomed.append(networkSnapCache) }
        networkCache = nil; networkSnapCache = nil
        joinedRoadAreas = RouteFirstNetworks.joinedAreas(); joinedRoadCache = []
        Doomed.free(&doomed)
    }

    /// Takes journeys for about `seconds`, so other work on the library is not kept waiting, and saves
    /// the roads once the last is done. Call it until `summary` is set. Cancelling the task stops it
    /// between journeys or inside one; nothing is saved until all are done.
    public func advanceRouteFirstRoads(_ ticket: RouteFirstRoadTicket, forSeconds seconds: TimeInterval = 1) throws -> RouteFirstRoadProgress {
        if ticket.isCurrent { return .init(done: 0, total: 0, summary: .init(alreadyCurrent: true)) }
        // Replaced by a later matching, or let go with the trip's caches: this one saves nothing.
        guard let run = routeFirstRun, run.ticket == ticket else { return .init(done: 0, total: 0, summary: .init(abandoned: true)) }
        do {
            let deadline = Date().addingTimeInterval(seconds)
            takeRouteFirstRoadsAhead(run)
            while !run.driver.isFinished {
                let t0 = DispatchTime.now().uptimeNanoseconds
                parseRouteFirstRoadsAhead(run)
                let t1 = DispatchTime.now().uptimeNanoseconds
                run.matchAhead(workers: routingWorkers)
                let t2 = DispatchTime.now().uptimeNanoseconds
                try run.step(bytes: { try self.rawNetwork(source: $0) }, verified: { self.bytesAlreadyVerified(RetainedRoadNetworkKey($0)) || self.bytesCheckedAhead($0) },
                             loaded: { self.rememberRoadAccess(source: $0, graph: $1) })
                RouteFirstTiming.add(parse: t1 - t0, matchAhead: t2 - t1, step: DispatchTime.now().uptimeNanoseconds - t2)
                if Date() >= deadline { break }
            }
            let progress = run.driver.progress
            guard run.driver.isFinished else { return .init(done: progress.done, total: progress.total, summary: nil) }
            routeFirstMatchesTakenAhead += run.aheadTaken
            let storeStart = DispatchTime.now().uptimeNanoseconds
            let summary = try storeRouteFirstRoads(run)
            RouteFirstTiming.report(store: DispatchTime.now().uptimeNanoseconds - storeStart, journeys: progress.total,
                                    builds: run.networks.preparedCount, ahead: (run.networks.preparedFromAhead, run.networks.preparedAheadWait), here: (run.networks.preparedHere, run.networks.preparedHereSeconds), again: run.networks.preparedAgain, wipes: run.networks.preparedWipes, buildSeconds: run.networks.prepareSeconds)
            run.stopAhead(); routeFirstRun = nil; roadGraphs.retainAreas([])
            ParallelWork.releaseAway(consume run)
            return .init(done: progress.done, total: progress.total, summary: summary)
        } catch { run.stopAhead(); routeFirstRun = nil; roadGraphs.retainAreas([]); throw error }
    }

    /// Lets the run take the areas parsed, and the indexes and graphs built, ahead of it by the session
    /// (`parseRouteFirstRoadsAhead`), each only in place of the same work on the same checked bytes.
    func takeRouteFirstRoadsAhead(_ run: RouteFirstRun) {
        let graphs = roadGraphs
        run.networks.parsedAhead = { dataset in
            let key = RetainedRoadNetworkKey(dataset)
            defer { graphs.release(key) }
            return graphs.graph(key)
        }
        run.networks.preparedAhead = { dataset, mode in graphs.prepared(RetainedRoadNetworkKey(dataset), mode: mode) }
        run.networks.readyAhead = { dataset, mode in graphs.readyPrepared(RetainedRoadNetworkKey(dataset), mode: mode) }
        run.networks.joinedAhead = { graphs.takeJoined($0) }
        run.networks.joinedReady = { graphs.readyJoined($0) }
    }

    /// Parses ahead, on threads of their own, the areas the next journeys are offered and this run does
    /// not hold yet: a few new areas each step (`RoadHolding`), never more than two a worker. Which areas a journey is offered
    /// and how its roads are found stay the driver's; an area parsed ahead is only taken in place of
    /// parsing the same checked bytes (`RouteFirstNetworks.parsedAhead`).
    func parseRouteFirstRoadsAhead(_ run: RouteFirstRun) {
        guard routingWorkers > 1 else { return }
        let window = run.driver.upcoming.prefix(min(routingWorkers * 4, roadHolding.journeysAhead))
        run.networks.offerAhead(window.flatMap { journey in
            ([journey.mode] + (journey.alternateMode.map { [$0] } ?? [])).map { (journey.travelled(by: $0), $0) }
        })
        // Joins built ahead that none of the next journeys ask for any more make room for those they do;
        // the order (nearest journey first, its own mode first) lets a sooner one take a later one's room.
        var wanted: [String] = []
        for journey in window {
            for mode in [journey.mode] + (journey.alternateMode.map { [$0] } ?? []) {
                for source in run.networks.offered(for: journey.travelled(by: mode), mode: mode)
                    where !run.networks.settled(source, mode) {
                    wanted.append(run.networks.preparedKey(source, mode))
                }
            }
        }
        roadGraphs.retainJoined(wanted)
        // The single areas of those journeys, nearest first, so the store never drops one needed soon
        // to make room for one needed later.
        var areas: [RetainedRoadNetworkKey] = []
        for journey in window {
            for mode in [journey.mode] + (journey.alternateMode.map { [$0] } ?? []) {
                for source in run.networks.offered(for: journey.travelled(by: mode), mode: mode) {
                    areas += source.map(RetainedRoadNetworkKey.init)
                }
            }
        }
        roadGraphs.retainAreas(areas)
        var started = 0
        let room = min(routingWorkers * 2, roadHolding.journeyAreasAhead)
        // The areas the loop below is likely to start have their bytes checked side by side first. Each
        // must have room beside those picked before it: one that fits only alone is not started once
        // they are, and its bytes would be read and checked for nothing.
        var likely: [NetworkDataset] = []
        var seen = Set<RetainedRoadNetworkKey>()
        var picked = 0
        gather: for journey in window {
            for mode in [journey.mode] + (journey.alternateMode.map { [$0] } ?? []) {
                for source in run.networks.offered(for: journey.travelled(by: mode), mode: mode) {
                    for dataset in source where !run.networks.holds(dataset) {
                        let key = RetainedRoadNetworkKey(dataset)
                        guard !seen.contains(key), roadGraphs.hasRoom(key, nodeCount: picked + dataset.nodeCount) else { continue }
                        seen.insert(key); picked += dataset.nodeCount
                        likely.append(dataset)
                        if likely.count >= room { break gather }
                    }
                }
            }
        }
        let checked = likely.count > 1 ? rawNetworks(likely) : [:]
        // An area not read above is read and checked by the thread that parses it; its check holds for
        // the driver only while the library stays as it is now (`bytesCheckedAhead`).
        let reader = database.networkBytesReader
        let stamp = RoutingTuning.keepsReads && !RoutingTuning.verifies ? try? database.networkBytesStamp() : nil
        for journey in window where started < room {
            for mode in [journey.mode] + (journey.alternateMode.map { [$0] } ?? []) where started < room {
                for source in run.networks.offered(for: journey.travelled(by: mode), mode: mode) {
                    defer { joinAhead(run, source, mode) }
                    for dataset in source where started < room && !run.networks.holds(dataset) {
                        let key = RetainedRoadNetworkKey(dataset)
                        guard !roadGraphs.holds(key) else { continue }
                        // A single area's index and graph for the journey's mode are built alongside.
                        let journeyModes: [RouteFirstMode] = source.count == 1 ? [mode] : []
                        if let early = checked[key] {
                            guard let bytes = early else { continue }
                            roadGraphs.parseAhead(key, bytes: bytes, nodeCount: dataset.nodeCount, modes: [], journeyModes: journeyModes)
                        } else {
                            let id = dataset.id, digest = dataset.contentDigest
                            roadGraphs.parseAhead(key, read: {
                                reader(id).flatMap { SHA256.hash(data: $0).map({ String(format: "%02x", $0) }).joined() == digest ? $0 : nil }
                            }, checkedAt: stamp, nodeCount: dataset.nodeCount, modes: [], journeyModes: journeyModes)
                        }
                        started += 1
                    }
                }
            }
        }
    }

    /// Starts joining several areas and building their index and graph for a mode ahead, once every
    /// part is held by the run or parsed (or being parsed) ahead: the join is what the driver would
    /// otherwise do on its own thread when it reaches the journey. One area is built the same way from
    /// its graph, held by the run or parsed ahead, unless it is being built with its parse.
    private func joinAhead(_ run: RouteFirstRun, _ source: [NetworkDataset], _ mode: RouteFirstMode) {
        guard let first = source.first, !run.networks.settled(source, mode) else { return }
        if source.count == 1, roadGraphs.holdsPrepared(RetainedRoadNetworkKey(first), mode: mode) { return }
        let key = run.networks.preparedKey(source, mode)
        guard !roadGraphs.holdsJoined(key) else { return }
        var parts: [(key: RetainedRoadNetworkKey, held: RoadNetwork?)] = []
        for dataset in source {
            let partKey = RetainedRoadNetworkKey(dataset)
            if let held = run.networks.held(dataset) { parts.append((partKey, held)) }
            else if roadGraphs.holds(partKey) { parts.append((partKey, nil)) }
            else { return }
        }
        roadGraphs.prepareJoinedAhead(key, parts: parts, mode: mode)
    }

    /// Whether an area's bytes were read and checked by the thread that parsed it ahead, with the
    /// library as it is now (as `bytesAlreadyVerified` for a check made here).
    func bytesCheckedAhead(_ dataset: NetworkDataset) -> Bool {
        guard RoutingTuning.keepsReads, !RoutingTuning.verifies,
              let stamp = roadGraphs.checkedStamp(RetainedRoadNetworkKey(dataset)) else { return false }
        return (try? database.networkBytesStamp()) == stamp
    }

    /// Lets go of a matching that will not be advanced again.
    public func endRouteFirstRoads(_ ticket: RouteFirstRoadTicket) {
        if routeFirstRun?.ticket == ticket { dropRouteFirstRun() }
    }

    /// Stops the matching held and lets go of it on a helper thread.
    /// Every way a run ends lets go of its ranking of the areas parsed ahead (`retainAreas([])`), so
    /// other work may take their room.
    private func dropRouteFirstRun() {
        guard let run = routeFirstRun else { return }
        run.stopAhead(); routeFirstRun = nil; roadGraphs.retainAreas([])
        ParallelWork.releaseAway(consume run)
    }

    /// The whole matching in one call, for callers that need not stay responsive meanwhile.
    @discardableResult public func computeRouteFirstRoads(tripID: UUID, parameters: RouteFirstParameters = .init(),
                                                          progress: (@Sendable (_ done: Int, _ total: Int) -> Void)? = nil) throws -> RouteFirstRoadSummary? {
        guard let ticket = try beginRouteFirstRoads(tripID: tripID, parameters: parameters) else { return nil }
        while true {
            let step = try advanceRouteFirstRoads(ticket, forSeconds: 1)
            progress?(step.done, step.total)
            if let summary = step.summary { return summary }
        }
    }

    // MARK: Saving

    /// The rows a finished matching stands for: one for every movement inside a journey, in the order
    /// of the analysis. A movement of a confident journey carries its slice of the route and the places
    /// the route gives its photos; any other carries no option, which records that the journey has no
    /// confident road for it.
    func routeFirstRows(_ run: RouteFirstRun, workspace: TripWorkspace) throws -> [RoadRouteProposal] {
        let tripID = workspace.revision.trip.id
        let accepted = try acceptedRecallMovementModes(workspace: workspace)
        let plan = try recallRoadRoutingPlan(workspace: workspace, acceptedModes: accepted, parameters: run.parameters)
        let skipped = Dictionary(plan.skipped.map { ($0.movementID, $0.reason) }, uniquingKeysWith: { first, _ in first })
        let constraints = try PhotoTrackRouteConstraints(observations: workspace.observations)
        let trusted = try trustedRecordedPhotoIDs(tripID: tripID)
        let created = Date()
        // Everything below is worked out from the run and the values just read: the database is not
        // reached again. One movement is cut in turn as before.
        let width = run.analysis.movements.count > 1 ? routingWorkers : 1
        let ahead = width > 1 ? try Self.routeFirstSelections(run, plan: plan, skipped: skipped, constraints: constraints, width: width) : nil
        let rows = try Self.routeFirstRows(run, tripID: tripID, plan: plan, skipped: skipped, constraints: constraints, trusted: trusted,
            created: created, ahead: ahead)
        if let ahead {
            routeFirstMovementsSelectedAhead += ahead.count
            // Under verification the rows are cut again one movement at a time and must say the same.
            if RoutingTuning.verifies, let plain = try? Self.routeFirstRows(run, tripID: tripID, plan: plan, skipped: skipped,
                constraints: constraints, trusted: trusted, created: created, ahead: nil) {
                precondition(plain.count == rows.count && zip(plain, rows).allSatisfy { a, b in
                    RouteFirstRoads.sameContent(a, b) && a.datasetID == b.datasetID && a.requestSignature == b.requestSignature
                        && a.drivingTimingVersion == b.drivingTimingVersion && a.options.map(\.path.matchingCost) == b.options.map(\.path.matchingCost)
                        && a.options.map(\.path.minimumDurationUnderProfile) == b.options.map(\.path.minimumDurationUnderProfile)
                }, "route-first rows cut ahead differ")
            }
        }
        return rows
    }

    /// What cutting one movement into its row needs of the finished run alone, worked out for every
    /// movement on `width` threads in the order of the analysis: the slice its journey gives (before any
    /// stretch driven through is added, which needs the movement before), its positions in order, the
    /// journeys it runs through, and the photo-track check when the row may draw a road. Each is what the
    /// loop of `routeFirstRows` would work out at that movement, under the same conditions; an error of
    /// the check is kept and thrown when the loop reaches the movement.
    struct RouteFirstRowSelection {
        typealias Held = (journey: RouteFirstJourney, result: RouteFirstResult?, piece: RouteFirstPiece?, last: RouteFirstJourney,
                          evidence: RouteFirstResult.Evidence?)
        var held: Held?
        var points: [TrackObservation] = []
        var journeys: [Int]? = nil
        var selection: Result<PhotoTrackRouteConstraints.Selection, Error>? = nil
    }

    static func routeFirstSelections(_ run: RouteFirstRun, plan: RecallRoadRoutingPlan, skipped: [UUID: RecallRoadRoutingSkip.Reason],
                                     constraints: PhotoTrackRouteConstraints, width: Int) throws -> [RouteFirstRowSelection] {
        try ParallelWork.orderedMap(run.analysis.movements, width: width) { movement -> RouteFirstRowSelection in
            guard let held = run.piece(for: movement) else { return RouteFirstRowSelection(held: nil) }
            var selected = RouteFirstRowSelection(held: held)
            let points = movement.pointIDs.compactMap { run.observations[$0] }
                .sorted(by: TripAnalyzer.inChainOrder)
            selected.points = points
            guard points.count == Set(movement.pointIDs).count, points.count >= 2, let first = points.first, let last = points.last else { return selected }
            // The slice a stretch driven through is added to comes from the same journeys: the mode is the same.
            let mode = held.result?.mode ?? held.journey.mode
            selected.journeys = movement.pointIDs.first.flatMap { run.observations[$0] }
                .flatMap { run.driver.parts(holding: movement, firstPoint: $0) }?.map(\.journey.id)
            if routeFirstMayDraw(movement, mode: mode, points: points, first: first, last: last, plan: plan, skipped: skipped) {
                selected.selection = Result { try constraints.select(photoPoints: points) }
            }
            return selected
        }
    }

    /// Whether a movement's row may carry a road line before its photos are checked against a track.
    static func routeFirstMayDraw(_ movement: MovementCandidate, mode: RouteFirstMode, points: [TrackObservation], first: TrackObservation,
                                  last: TrackObservation, plan: RecallRoadRoutingPlan, skipped: [UUID: RecallRoadRoutingSkip.Reason]) -> Bool {
        mode.transportMode == nil && first.timestamp < last.timestamp && points.allSatisfy { $0.origin.isPhotoEvidence }
            && !plan.flying.contains(movement.id) && !plan.taxiing.contains(movement.id)
            && !(skipped[movement.id].map { [.nonRoadOnly, .insufficientEvidence, .tooManyPoints, .uncertainLocation].contains($0) } ?? false)
    }

    /// The rows of `routeFirstRows`, cut one movement after another. `ahead` holds what was worked out
    /// for each movement beforehand (`routeFirstSelections`); without it each is worked out here.
    static func routeFirstRows(_ run: RouteFirstRun, tripID: UUID, plan: RecallRoadRoutingPlan, skipped: [UUID: RecallRoadRoutingSkip.Reason],
                               constraints: PhotoTrackRouteConstraints, trusted: Set<UUID>, created: Date,
                               ahead: [RouteFirstRowSelection]?) throws -> [RoadRouteProposal] {
        let analysis = run.analysis
        var rows: [RoadRouteProposal] = []
        // Where the movement before ended along the same journey's route. The next slice begins there, so
        // a stretch the journey drove through but the analysis holds no movement for is still drawn
        // (`RouteFirstRoads.drivesThrough`): a stale fix made it look like a stay.
        var reached: (journey: RouteFirstJourney.ID, movementEnd: Date, meters: Double, last: TrackObservation?)?
        var heldUntil = Date.distantPast
        let staleFixes = Set(run.plan.weak.filter(\.rule.isStaleFix).map(\.observationID))
        let ordered = RouteFirstJourneys.ordered(Array(run.observations.values))
        for (index, movement) in analysis.movements.enumerated() {
            defer { heldUntil = max(heldUntil, movement.end) }
            try Task.checkCancellation()
            let selected = ahead?[index]
            let sliced: RouteFirstRowSelection.Held? = if let selected { selected.held } else { run.piece(for: movement) }
            guard var held = sliced else { if movement.end >= heldUntil { reached = nil }; continue }
            var routeStart: Date?
            // No movement of the analysis may reach into the stretch.
            if let before = reached, before.journey == held.journey.id, before.movementEnd < movement.start, heldUntil <= before.movementEnd,
               let own = held.piece, let joined = run.piece(for: movement, startingAt: before.meters), let longer = joined.piece,
               RouteFirstRoads.drivesThrough(meters: longer.distanceMeters - own.distanceMeters, from: before.movementEnd, to: movement.start,
                   endedAt: before.last, positions: ordered, staleFixes: staleFixes, mode: held.result?.mode ?? held.journey.mode, parameters: run.parameters) {
                held = joined; routeStart = before.movementEnd
            }
            // A movement inside the time of an earlier one (another source of positions) is not where the
            // travel had reached.
            if movement.end >= heldUntil {
                reached = run.driver.results[held.last.id]?.endMeters(of: movement)
                    .map { (held.last.id, movement.end, $0, movement.pointIDs.last.flatMap { run.observations[$0] }) }
            }
            let points = selected?.points ?? movement.pointIDs.compactMap { run.observations[$0] }
                .sorted(by: TripAnalyzer.inChainOrder)
            guard points.count == Set(movement.pointIDs).count, points.count >= 2, let first = points.first, let last = points.last else { continue }
            let mode = held.result?.mode ?? held.journey.mode
            // Every area the move's journeys were matched over, the first journey's first area first: the
            // row is named by that one and lists the others (`RoadRouteProposal.otherAreas`).
            let parts: [Int]? = if let selected { selected.journeys } else {
                movement.pointIDs.first.flatMap { run.observations[$0] }
                    .flatMap { run.driver.parts(holding: movement, firstPoint: $0) }?.map(\.journey.id)
            }
            let journeys = parts ?? [held.journey.id]
            var areas: [NetworkDataset] = []
            for journey in journeys {
                for area in run.driver.sources[journey] ?? [] where !areas.contains(where: { $0.id == area.id }) { areas.append(area) }
            }
            let source = run.driver.sources[held.journey.id]?.first
            // A slice is a road line of a walk, a ride or a drive between photos. A train or a ferry, an
            // aircraft on the ground or in the air, a move with a recorded track of its own, and a move
            // whose positions cannot anchor a road keep what draws them today.
            var drawable = routeFirstMayDraw(movement, mode: mode, points: points, first: first, last: last, plan: plan, skipped: skipped)
            if drawable {
                let selection = try selected?.selection?.get() ?? constraints.select(photoPoints: points)
                drawable = selection.unknownReason == nil && selection.supportingTrackPoints.isEmpty
            }
            var options: [RoadRouteOption] = [], moves: [RoadPositionAdjustment] = []
            if drawable, let piece = held.piece, piece.geometry.count >= 2, piece.distanceMeters > 0,
               piece.geometry.contains(where: { $0 != piece.geometry[0] }) {
                var path = NetworkPath(id: UUID(), mode: mode.roadMode, waypointNodeIDs: [], nodeIDs: [], wayIDs: piece.wayIDs,
                    geometry: piece.geometry, distanceMeters: piece.distanceMeters, matchingCost: held.result?.route?.score ?? 0,
                    minimumDurationUnderProfile: piece.minimumSeconds, minimumLegDurations: [], feasibleUnderProfile: true,
                    method: RouteFirstRoads.method + (held.evidence == .anchorsOnly ? "; no photo between the anchors confirms it" : ""),
                    assumptions: RouteFirstRoads.assumptions)
                path.accessWalk = piece.accessWalk
                options = [RoadRouteOption(path: path, snaps: [])]
                // Where the route puts each photo of the move. Only a position the photo itself recorded
                // is moved, never one the owner placed or trusts; a position the owner trusts is passed
                // by the route and stays where it is. Every place is kept here with its basis; which of
                // them the map shows is decided when it is drawn (`RouteFirstRoads.places`).
                for placement in piece.placements {
                    guard let placed = placement.placed, placed != placement.recorded, placement.basis != .unplaced, placement.basis != .ownerVia,
                          let point = run.observations[placement.observationID], point.origin == .photoGPS, point.coordinate == placement.recorded,
                          RoadSideCorrection.isMovable(point, trustedPhotoIDs: trusted), !moves.contains(where: { $0.observationID == point.id }) else { continue }
                    moves.append(RoadPositionAdjustment(observationID: point.id, recorded: placement.recorded, placed: placed, basis: placement.basis,
                        reason: placement.basis == .timeInterpolated && placement.weakRule == .unreachable ? .unreachable : nil))
                }
            }
            guard let source else {
                // No area was offered for the journey: nothing to name the row by, and nothing to supersede.
                continue
            }
            var row = RoadRouteProposal(id: UUID(), tripID: tripID, analysisID: analysis.id, analysisSignature: analysis.inputSignature,
                movementID: movement.id, datasetID: source.id, datasetDigest: source.contentDigest, mode: mode.roadMode,
                maximumSnapDistance: run.parameters.maximumPlacementMeters, requestSignature: run.signature, points: points, isPartial: false,
                options: options, unknownReason: nil, createdAt: created)
            if mode.roadMode == .driving { row.drivingTimingVersion = DrivingTimingProfile.version }
            if !moves.isEmpty { row.positionAdjustments = moves }
            if !options.isEmpty { row.routeStart = routeStart }
            let others = areas.filter { $0.id != source.id }
            if !options.isEmpty, !others.isEmpty { row.otherAreas = others.map { .init(id: $0.id, digest: $0.contentDigest) } }
            rows.append(row)
        }
        return rows
    }

    /// The newest route-first row of each movement among `proposals` (those of one analysis, in the
    /// order they were saved): the movement's slice, or the record that it has none.
    static func currentRouteFirstRows(_ proposals: [RoadRouteProposal]) -> [UUID: RoadRouteProposal] {
        var newest: [UUID: RoadRouteProposal] = [:]
        for proposal in proposals where proposal.isRouteFirst { newest[proposal.movementID] = proposal }
        return newest
    }

    /// Saves a finished matching, in one transaction and only while the trip is as it was matched.
    /// Rows are added, never changed: a movement whose newest row already says the same is left alone,
    /// so matching again writes nothing new, and going back to inputs matched before writes only what
    /// differs. A movement that has a slice and gets no row from this matching (no journey holds it any
    /// more, or no area is offered for its journey) gets a record with no road: the slice is taken back.
    private func storeRouteFirstRoads(_ run: RouteFirstRun) throws -> RouteFirstRoadSummary {
        var summary = RouteFirstRoadSummary()
        let counters = run.driver.counters
        summary.plannedJourneys = counters.plannedJourneys
        summary.journeys = run.driver.journeys.count
        for journey in run.driver.journeys {
            guard let result = run.driver.results[journey.id], result.isConfident else { continue }
            summary.confidentJourneys += 1
            if result.evidence == .anchorsOnly { summary.anchorsOnlyJourneys += 1 }
        }
        summary.matches = counters.matches
        summary.matchSeconds = counters.matchSeconds
        summary.prepareSeconds = run.networks.prepareSeconds
        summary.preparedGraphs = run.networks.preparedCount
        summary.unreadableAreas = run.networks.unreadableCauses
        let ahead = roadGraphs.takeNotes()
        summary.aheadFailures = ahead.failed; summary.aheadSkipped = ahead.skipped.count
        try database.execute("BEGIN IMMEDIATE")
        do {
            let tripID = run.ticket.tripID
            let workspace = try tripWorkspace(tripID: tripID)
            guard !workspace.isAnalysisStale, !workspace.isHistorical, workspace.revision.id == run.revisionID,
                  let analysis = workspace.analysis, analysis.id == run.analysis.id, analysis.inputSignature == run.analysis.inputSignature,
                  try routeFirstInputs(workspace: workspace, analysis: analysis, parameters: run.parameters).digest == run.inputs.digest else {
                try database.execute("COMMIT")
                summary.abandoned = true
                summary.wallSeconds = Date().timeIntervalSince(run.began)
                return summary
            }
            let rows = try routeFirstRows(run, workspace: workspace)
            let saved = try routingSnapshot(tripID: tripID, analysisID: analysis.id).proposals.filter {
                $0.tripID == tripID && $0.analysisID == analysis.id && $0.analysisSignature == analysis.inputSignature
            }
            let current = Self.currentRouteFirstRows(saved)
            var newestSignature = saved.last(where: \.isRouteFirst)?.requestSignature
            for row in rows {
                summary.movementsInJourneys += 1
                if let option = row.options.first {
                    summary.pieces += 1; summary.pieceMeters += option.path.distanceMeters
                    summary.photosPlaced += row.positionAdjustments?.count ?? 0
                    summary.photosPlacedByTime += row.positionAdjustments?.filter { $0.basis == .timeInterpolated }.count ?? 0
                } else { summary.unrouted += 1 }
                if let kept = current[row.movementID], RouteFirstRoads.sameContent(kept, row) { continue }
                try database.insert(row, id: row.id, kind: "roadProposal")
                summary.rowsWritten += 1; newestSignature = row.requestSignature
            }
            let answered = Set(rows.map(\.movementID)), created = Date()
            for movement in run.analysis.movements {
                guard !answered.contains(movement.id), let kept = current[movement.id], !kept.options.isEmpty else { continue }
                var row = RoadRouteProposal(id: UUID(), tripID: tripID, analysisID: analysis.id, analysisSignature: analysis.inputSignature,
                    movementID: movement.id, datasetID: kept.datasetID, datasetDigest: kept.datasetDigest, mode: kept.mode,
                    maximumSnapDistance: run.parameters.maximumPlacementMeters, requestSignature: run.signature, points: kept.points, isPartial: false,
                    options: [], unknownReason: nil, createdAt: created)
                row.drivingTimingVersion = kept.drivingTimingVersion
                try database.insert(row, id: row.id, kind: "roadProposal")
                summary.rowsWritten += 1; newestSignature = row.requestSignature
            }
            // The newest row names the run: when nothing differed but the inputs or the areas did, one row
            // is written again under the new signature, so the next computation finds the matching done.
            if newestSignature != run.signature, let marker = rows.first(where: { !$0.options.isEmpty }) ?? rows.first {
                try database.insert(marker, id: marker.id, kind: "roadProposal")
                summary.rowsWritten += 1
            }
            tripRoutingCache = nil
            try Task.checkCancellation()
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        summary.wallSeconds = Date().timeIntervalSince(run.began)
        return summary
    }
}



/// Where the route-first matching spends its time, printed once at the end when TRAILBACK_SNAPSHOT_TRACE is set (ms).
enum RouteFirstTiming {
    private static let on = ProcessInfo.processInfo.environment["TRAILBACK_SNAPSHOT_TRACE"] != nil
    private static let lock = NSLock()
    nonisolated(unsafe) private static var parse: UInt64 = 0, matchAhead: UInt64 = 0, step: UInt64 = 0, calls = 0
    nonisolated(unsafe) private static var preparedNs: UInt64 = 0, preparedCalls = 0, aheadNs: UInt64 = 0, aheadCalls = 0, aheadHits = 0
    static func addPrepared(_ ns: UInt64) { guard on else { return }; lock.lock(); preparedNs += ns; preparedCalls += 1; lock.unlock() }
    static func addAhead(_ ns: UInt64) { guard on else { return }; lock.lock(); aheadNs += ns; aheadCalls += 1; lock.unlock() }
    static func add(parse p: UInt64, matchAhead m: UInt64, step s: UInt64) {
        guard on else { return }
        lock.lock(); defer { lock.unlock() }
        parse += p; matchAhead += m; step += s; calls += 1
    }
    static func report(store: UInt64, journeys: Int, builds: Int, ahead: (Int, Double), here: (Int, Double), again: Int, wipes: Int, buildSeconds: Double) {
        guard on else { return }
        lock.lock(); defer { lock.unlock() }
        FileHandle.standardError.write(Data("snapshot.journeys \(journeys) journeys, \(calls) steps: parse ahead \(parse / 1_000_000) ms, match ahead \(matchAhead / 1_000_000) ms, driver step \(step / 1_000_000) ms (of which areas prepared \(preparedCalls) times \(preparedNs / 1_000_000) ms, matches taken from ahead \(aheadCalls) asks \(aheadNs / 1_000_000) ms), \(builds) area sets built (\(again) of them built before and let go of, held ones let go of \(wipes) times; \(ahead.0) taken from ahead after waiting \(Int(ahead.1 * 1000)) ms, \(here.0) indexed here in \(Int(here.1 * 1000)) ms) in \(Int(buildSeconds * 1000)) ms, store \(store / 1_000_000) ms\n".utf8))
        parse = 0; matchAhead = 0; step = 0; calls = 0; preparedNs = 0; preparedCalls = 0; aheadNs = 0; aheadCalls = 0
    }
}
