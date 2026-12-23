import Foundation

/// What a replay of one trip measured: today's stored per-movement roads against the route-first
/// matcher over the same analysis and the same stored networks. Numbers only; nothing is saved.
public struct RouteFirstReplay: Codable, Sendable {
    public struct Baseline: Codable, Sendable {
        /// Movements with a stored road that fits its photo times (what the map draws).
        public var drawnMovements = 0
        public var drawnRoadMeters = 0.0
        public var drawnStraightMeters = 0.0
        /// Drawn roads more than 1.5 times their straight length and at least 300 m longer.
        public var drawnWrinkles = 0
        /// Stored first options of any (movement, mode): how many there are, and how many are wrinkled
        /// (long by the same test, or not travellable in the recorded time).
        public var firstOptions = 0
        public var firstOptionWrinkles = 0
        /// Photos shared by two adjacent drawn movements and snapped more than 15 m apart by them.
        public var sharedPhotos = 0
        public var splitSnaps = 0
    }
    /// For route-first, `sharedPhotos` are photos two confident journeys meet at, and `splitSnaps` those
    /// where the one route ends more than 15 m from where the other begins.
    public struct RouteFirst: Codable, Sendable {
        /// Journeys as planned, and after those with no route were cut at their longest gap.
        public var plannedJourneys = 0
        public var splitJourneys = 0
        public var trimmedJourneys = 0
        public var journeys = 0
        public var confidentJourneys = 0
        public var failures: [String: Int] = [:]
        public var noNetworkJourneys = 0
        public var journeyRoadMeters = 0.0
        public var journeyPhotoOrderMeters = 0.0
        /// Confident journeys more than 1.5 times the photo-order line and at least 300 m longer.
        public var journeyWrinkles = 0
        /// Confident journeys by what stands behind them: photos on the route, or the two ends only.
        public var anchorsOnlyJourneys = 0
        public var anchorsOnlyMeters = 0.0
        public var anchorsOnlyOver5km = 0
        /// Confident journeys with photos on them that still hold a stretch longer than
        /// `maximumUnsupportedMeters` with none, and the length of those stretches.
        public var longUnsupportedStretches = 0
        public var longUnsupportedMeters = 0.0
        public var coveredMovements = 0
        public var pieceRoadMeters = 0.0
        /// The line through the recorded positions of each piece's movement: the baseline's measure.
        public var pieceStraightMeters = 0.0
        /// Pieces long by the baseline's own test (1.5 times the line through the recorded positions and
        /// 300 m more), pieces the mode's ceiling cannot cover in the movement's time plus 20 s, and
        /// pieces that are either.
        public var pieceLongWrinkles = 0
        public var pieceInfeasible = 0
        public var pieceWrinkles = 0
        /// Of the long pieces, those whose movement holds a stale fix: its recorded position is not
        /// where the photo was taken, so the recorded line is shorter than the travel.
        public var pieceLongWithStaleFix = 0
        /// Movements inside a confident journey that still got no slice of its route.
        public var confidentWithoutPiece = 0
        /// Journeys that began exactly where an earlier one placed the shared photo, and earlier
        /// journeys navigated again to end where the next one had to begin.
        public var sharedStarts = 0
        public var sharedEnds = 0
        /// Journeys cut around one stretch their route failed on.
        public var legSplitJourneys = 0
        public var anchorGapsOver50 = 0
        public var sharedPhotos = 0
        public var splitSnaps = 0
        public var viaPoints = 0
        public var placedFirm = 0
        public var unplacedFirm = 0
        public var firmMovedMedianMeters = 0.0
        public var firmMovedMaximumMeters = 0.0
        public var anchorMovedMedianMeters = 0.0
        public var anchorMovedMaximumMeters = 0.0
        public var anchorsMovedOver100 = 0
        public var weakMovedOver1000 = 0
        public var placedWeak = 0
        public var unplacedWeak = 0
        public var weakMovedMedianMeters = 0.0
        public var weakMovedMaximumMeters = 0.0
        public var weakByRule: [String: Int] = [:]
        public var verifiedStays = 0
        public var rejectedStays: [String: Int] = [:]
        public var stationaryStretches = 0
        public var uncrossedSteps = 0
        public var modes: [String: Int] = [:]
        public var matchSeconds = 0.0
        public var wallSeconds = 0.0
        /// Calls of the matcher, and the areas' indexes and graphs built for them (with the time that took).
        public var matches = 0
        public var preparedGraphs = 0
        public var prepareSeconds = 0.0
    }
    /// One journey both sides drew, where today's road is much longer than the route-first one.
    public struct RemovedDetour: Codable, Sendable {
        public let journey: Int
        public let mode: String
        public let movements: Int
        public let photos: Int
        public let weakPhotos: Int
        public let baselineMeters: Double
        public let routeFirstMeters: Double
        public let photoOrderMeters: Double
        public let elapsedSeconds: Double
    }
    public var days = 0
    public var photos = 0
    public var positions = 0
    public var movements = 0
    public var visits = 0
    public var baseline = Baseline()
    public var routeFirst = RouteFirst()
    /// Movements both sides drew: their road length either way.
    public var commonMovements = 0
    public var commonBaselineMeters = 0.0
    public var commonRouteFirstMeters = 0.0
    /// Of those, how many are wrinkled on either side (long by the same test; a piece also when it
    /// cannot be travelled in its time).
    public var commonBaselineWrinkles = 0
    public var commonRouteFirstWrinkles = 0
    /// Movements only one side drew.
    public var onlyBaseline = 0
    public var onlyRouteFirst = 0
    /// Why the baseline's movement has no route-first piece: its journey has no confident route, it
    /// lies in a confident journey all the same, or it is in no single journey.
    public var onlyBaselineNoConfident = 0
    public var onlyBaselineInConfident = 0
    public var onlyBaselineOutside = 0
    /// Of the movements only route-first drew: those the baseline has no stored proposal for at all
    /// (never attempted), those of the unknown-interval kind, and those whose journey rests on its two
    /// ends only; with the road length of each group.
    public var onlyRouteFirstNeverAttempted = 0
    public var onlyRouteFirstGapKind = 0
    public var onlyRouteFirstAnchorsOnly = 0
    public var onlyRouteFirstMeters = 0.0
    public var onlyRouteFirstAnchorsOnlyMeters = 0.0
    public var removedDetours: [RemovedDetour] = []
    /// Per-journey lines for reading: index, mode, anchors, counts, lengths, outcome. No coordinates.
    public var journeyLines: [String] = []
    /// One line per wrinkled piece and per photo two journeys placed apart: lengths and times only.
    public var wrinkleLines: [String] = []
    public var splitLines: [String] = []
}

extension LibrarySession {
    /// The library's trips in order of their start, for choosing one to replay.
    public func routeFirstReplayTrips() throws -> [(id: UUID, days: Int, photos: Int, start: Date, timeZoneID: String)] {
        let trips: [TravelTrip] = try currentTrips().map(\.trip).sorted { (a: TravelTrip, b: TravelTrip) -> Bool in
            a.start == b.start ? a.id.uuidString < b.id.uuidString : a.start < b.start
        }
        return trips.map { (trip: TravelTrip) -> (id: UUID, days: Int, photos: Int, start: Date, timeZoneID: String) in
            let days: Double = trip.end.timeIntervalSince(trip.start) / 86_400
            return (id: trip.id, days: Int(days.rounded(.up)), photos: trip.photoIDs.count, start: trip.start, timeZoneID: trip.timeZoneID)
        }
    }

    /// Runs one trip through today's stored roads (read as saved) and through the route-first matcher.
    /// Reads only. `pictureDirectory` receives one JSON file per removed detour, in metres from the
    /// journey's start, for drawing the graph, the photos and both routes outside the repository.
    public func replayRouteFirst(tripID: UUID, parameters: RouteFirstParameters = .init(), pictureDirectory: URL? = nil,
                                 pictureLimit: Int = 0, maximumDatasetsPerJourney: Int = 3, pictureJourneys: Set<Int> = [],
                                 newPictureLimit: Int = 0, splitsAtGaps: Bool = true) throws -> RouteFirstReplay {
        let began = Date()
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis else { throw LibraryError.temporal(String(localized: "먼저 이동 구간을 분석하세요.")) }
        var replay = RouteFirstReplay()
        let trip = workspace.revision.trip
        replay.days = Int((trip.end.timeIntervalSince(trip.start) / 86_400).rounded(.up))
        replay.photos = trip.photoIDs.count
        replay.positions = workspace.observations.count
        replay.movements = analysis.movements.count
        replay.visits = analysis.visits.count
        let observations = Dictionary(workspace.observations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func straight(_ ids: [UUID]) -> Double {
            let points = ids.compactMap { observations[$0] }
            return zip(points, points.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0.coordinate, $1.1.coordinate) }
        }
        func wrinkled(road: Double, straight: Double) -> Bool { road > 1.5 * straight && road - straight > 300 }

        // Baseline: the newest stored proposal of each movement and mode, as saved.
        let stored = try routingSnapshot(tripID: tripID, analysisID: analysis.id).proposals.filter {
            $0.analysisID == analysis.id && $0.analysisSignature == analysis.inputSignature && $0.hasCurrentTiming
        }
        var newest: [UUID: [RoadMode: RoadRouteProposal]] = [:]
        for proposal in stored { newest[proposal.movementID, default: [:]][proposal.mode] = proposal }
        var drawn: [UUID: (proposal: RoadRouteProposal, option: RoadRouteOption)] = [:]
        for movement in analysis.movements {
            guard let modes = newest[movement.id] else { continue }
            for mode in [RoadMode.walking, .cycling, .driving] {
                guard let proposal = modes[mode], let first = proposal.options.first else { continue }
                replay.baseline.firstOptions += 1
                if first.path.feasibleUnderProfile != true || wrinkled(road: first.path.distanceMeters, straight: straight(proposal.points.map(\.id))) {
                    replay.baseline.firstOptionWrinkles += 1
                }
                if drawn[movement.id] == nil, !proposal.isPartial, let option = proposal.options.first(where: { $0.path.feasibleUnderProfile == true }) {
                    drawn[movement.id] = (proposal, option)
                }
            }
            if let line = drawn[movement.id] {
                let direct = straight(line.proposal.points.map(\.id))
                replay.baseline.drawnMovements += 1
                replay.baseline.drawnRoadMeters += line.option.path.distanceMeters
                replay.baseline.drawnStraightMeters += direct
                if wrinkled(road: line.option.path.distanceMeters, straight: direct) { replay.baseline.drawnWrinkles += 1 }
            }
        }
        var snapsByPhoto: [UUID: [GeoCoordinate]] = [:]
        for line in drawn.values {
            guard line.option.snaps.count == line.proposal.points.count, let first = line.proposal.points.first,
                  let last = line.proposal.points.last, first.id != last.id else { continue }
            snapsByPhoto[first.id, default: []].append(line.option.snaps[0].coordinate)
            snapsByPhoto[last.id, default: []].append(line.option.snaps[line.option.snaps.count - 1].coordinate)
        }
        for snaps in snapsByPhoto.values where snaps.count >= 2 {
            replay.baseline.sharedPhotos += 1
            if snaps.dropFirst().contains(where: { GeoMath.distance(snaps[0], $0) > 15 }) { replay.baseline.splitSnaps += 1 }
        }

        // Route-first over the same analysis, by the procedure the app's route computation follows
        // (`RouteFirstRun`, `RouteFirstDriver`); nothing is saved here.
        let run = try makeRouteFirstRun(workspace: workspace, analysis: analysis, parameters: parameters, splitsAtGaps: splitsAtGaps,
            maximumDatasetsPerJourney: maximumDatasetsPerJourney)
        let plan = run.plan
        replay.routeFirst.plannedJourneys = plan.journeys.count
        replay.routeFirst.verifiedStays = plan.stays.count
        replay.routeFirst.stationaryStretches = plan.stationaryStretches
        replay.routeFirst.uncrossedSteps = plan.uncrossedSteps
        for rejection in plan.rejectedStays.values { replay.routeFirst.rejectedStays[rejection.rawValue, default: 0] += 1 }
        for weak in plan.weak { replay.routeFirst.weakByRule[weak.rule.rawValue, default: 0] += 1 }
        if routingWorkers > 1 {
            // As the app's computation takes them (`advanceRouteFirstRoads`): the next journeys' areas are
            // parsed, and their matches worked out, ahead on other threads, and each is taken only in place
            // of the same work on the same inputs. Nothing is written: no area's access summary is kept.
            takeRouteFirstRoadsAhead(run)
            defer { run.stopAhead() }
            while !run.driver.isFinished {
                try Task.checkCancellation()
                parseRouteFirstRoadsAhead(run)
                run.matchAhead(workers: routingWorkers)
                try run.step(bytes: { try self.rawNetwork(source: $0) }, verified: { self.bytesAlreadyVerified(RetainedRoadNetworkKey($0)) })
            }
            routeFirstMatchesTakenAhead += run.aheadTaken
        } else {
            while !run.driver.isFinished {
                try Task.checkCancellation()
                try run.step(bytes: { try self.rawNetwork(source: $0) })
            }
        }
        let journeys = run.driver.journeys, results = run.driver.results, usedDataset = run.driver.sources
        let counters = run.driver.counters
        replay.routeFirst.trimmedJourneys = counters.trimmedJourneys
        replay.routeFirst.legSplitJourneys = counters.legSplitJourneys
        replay.routeFirst.splitJourneys = counters.splitJourneys
        replay.routeFirst.noNetworkJourneys = counters.noNetworkJourneys
        replay.routeFirst.modes = counters.modes
        replay.routeFirst.sharedStarts = counters.sharedStarts
        replay.routeFirst.sharedEnds = counters.sharedEnds
        replay.routeFirst.matchSeconds = counters.matchSeconds
        replay.routeFirst.matches = counters.matches
        replay.routeFirst.prepareSeconds = run.networks.prepareSeconds
        replay.routeFirst.preparedGraphs = run.networks.preparedCount
        func network(_ sources: [NetworkDataset]) throws -> RoadNetwork { try run.networks.network(sources, bytes: { try self.rawNetwork(source: $0) }) }

        // Metrics.
        replay.routeFirst.journeys = journeys.count
        var firmMoves: [Double] = [], weakMoves: [Double] = [], anchorMoves: [Double] = []
        var placedByPhoto: [UUID: [GeoCoordinate]] = [:]
        var placedBy: [UUID: [String]] = [:]
        var pieces: [UUID: RouteFirstPiece] = [:]
        var lineOfJourney: [Int: Int] = [:]
        for journey in journeys {
            let firm = journey.firmPoints
            var line = "J\(journey.id) \(results[journey.id]?.mode.rawValue ?? journey.mode.rawValue) \(journey.start.kind.rawValue)>\(journey.end.kind.rawValue) "
                + "firm=\(firm.count) weak=\(journey.weak.count) t=\(Int(journey.elapsedSeconds))s"
                + " from=\(firm.first.map { ISO8601DateFormatter().string(from: $0.timestamp) } ?? "-")"
            defer { lineOfJourney[journey.id] = replay.journeyLines.count; replay.journeyLines.append(line) }
            guard let result = results[journey.id] else { line += " no-network"; continue }
            if let route = result.route {
                line += " road=\(Int(route.distanceMeters))m order=\(Int(route.photoOrderMeters))m via=\(route.viaObservationIDs.count)"
                    + " out=\(route.outliers)/\(route.voters) on=\(route.supporters) late=\(route.lateLegs) cannot=\(route.impossibleLegs)"
                    + " gaps=\(Int(route.startGapMeters))/\(Int(route.endGapMeters))m score=\(String(format: "%.2f", route.score))"
                if route.accessStartMeters > 0 || route.accessEndMeters > 0 {
                    line += " walks=\(Int(route.accessStartMeters))/\(Int(route.accessEndMeters))m"
                }
                // A journey planned as a walk and driven: the other mode was asked for, or the walk was too fast to
                // be one (`AccessLegs.isTooFastForAWalk`, with `splitsFastWalks`).
                if journey.mode == .walking, !journey.modeIsOwners, result.mode == .driving {
                    let firm = journey.firmPoints
                    let straight = firm.count >= 2 ? GeoMath.distance(firm[0].coordinate, firm[firm.count - 1].coordinate) : 0
                    line += " PLANNED-WALK-DRIVEN straight=\(Int(straight))m"
                }
            }
            guard result.isConfident, let route = result.route else {
                let reason = result.failure?.rawValue ?? "unknown"
                replay.routeFirst.failures[reason, default: 0] += 1
                line += " FAIL=\(reason)"
                continue
            }
            replay.routeFirst.confidentJourneys += 1
            replay.routeFirst.journeyRoadMeters += route.distanceMeters
            replay.routeFirst.journeyPhotoOrderMeters += route.photoOrderMeters
            replay.routeFirst.viaPoints += route.viaObservationIDs.count
            if result.evidence == .anchorsOnly {
                replay.routeFirst.anchorsOnlyJourneys += 1
                replay.routeFirst.anchorsOnlyMeters += route.distanceMeters
                if route.distanceMeters > 5_000 { replay.routeFirst.anchorsOnlyOver5km += 1 }
                line += " ENDS-ONLY"
            }
            replay.routeFirst.anchorGapsOver50 += [route.startGapMeters, route.endGapMeters].filter { $0 > 50 }.count
            if result.evidence == .photos, route.longestUnsupportedMeters > parameters.maximumUnsupportedMeters {
                replay.routeFirst.longUnsupportedStretches += 1
                replay.routeFirst.longUnsupportedMeters += route.longestUnsupportedMeters
                line += " BARE=\(Int(route.longestUnsupportedMeters))m"
            }
            if wrinkled(road: route.distanceMeters, straight: route.photoOrderMeters) { replay.routeFirst.journeyWrinkles += 1; line += " LONG" }
            let unreachable = result.placements.filter { $0.weakRule == .unreachable }
            if !unreachable.isEmpty {
                line += " UNREACHABLE=" + unreachable.map { "\((run.observations[$0.observationID]?.recallPhotoID ?? $0.observationID).uuidString.prefix(8))@\(Int($0.movedMeters ?? -1))m" }.joined(separator: ",")
            }
            for placement in result.placements {
                let ends = placement.observationID == journey.start.observation.id || placement.observationID == journey.end.observation.id
                let isStart = placement.observationID == journey.start.observation.id
                if ends, let placed = isStart ? route.geometry.first : route.geometry.last {
                    placedByPhoto[placement.observationID, default: []].append(placed)
                    placedBy[placement.observationID, default: []].append("J\(journey.id) \(result.mode.rawValue) "
                        + "\(isStart ? "start" : "end") \((isStart ? journey.start.kind : journey.end.kind).rawValue) gap=\(Int(isStart ? route.startGapMeters : route.endGapMeters))m")
                }
                if ends { anchorMoves.append(isStart ? route.startGapMeters : route.endGapMeters) }
                else if placement.weakRule == nil {
                    if let moved = placement.movedMeters { firmMoves.append(moved) } else { replay.routeFirst.unplacedFirm += 1 }
                } else if let moved = placement.movedMeters { weakMoves.append(moved) } else { replay.routeFirst.unplacedWeak += 1 }
            }
        }
        for (photo, placed) in placedByPhoto.sorted(by: { $0.key.uuidString < $1.key.uuidString }) where placed.count >= 2 {
            replay.routeFirst.sharedPhotos += 1
            if placed.dropFirst().contains(where: { GeoMath.distance(placed[0], $0) > 15 }) {
                replay.routeFirst.splitSnaps += 1
                replay.splitLines.append((placedBy[photo] ?? []).joined(separator: " | ") + " apart=\(Int(GeoMath.distance(placed[0], placed[placed.count - 1])))m")
            }
        }
        func median(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.sorted()[values.count / 2] }
        replay.routeFirst.placedFirm = firmMoves.count
        replay.routeFirst.firmMovedMedianMeters = median(firmMoves)
        replay.routeFirst.firmMovedMaximumMeters = firmMoves.max() ?? 0
        replay.routeFirst.anchorMovedMedianMeters = median(anchorMoves)
        replay.routeFirst.anchorMovedMaximumMeters = anchorMoves.max() ?? 0
        replay.routeFirst.anchorsMovedOver100 = anchorMoves.filter { $0 > 100 }.count
        replay.routeFirst.weakMovedOver1000 = weakMoves.filter { $0 > 1000 }.count
        replay.routeFirst.placedWeak = weakMoves.count
        replay.routeFirst.weakMovedMedianMeters = median(weakMoves)
        replay.routeFirst.weakMovedMaximumMeters = weakMoves.max() ?? 0

        // Cut back to today's movements and compare the two sides movement by movement.
        var journeyOfMovement: [UUID: Int] = [:]
        var pieceWrinkled = Set<UUID>()
        // Each movement's slice depends on the finished run alone: on several threads they are worked out
        // together, put back in the order of the movements, and counted below one after another as before.
        let movements = analysis.movements
        let width = movements.count > 1 ? routingWorkers : 1
        let slices: [RouteFirstRowSelection.Held?]
        if width > 1 {
            slices = try ParallelWork.orderedMap(movements, width: width, observesTask: false) { run.piece(for: $0) }
            routeFirstReplayPiecesAhead += slices.count
            if RoutingTuning.verifies { Self.checkReplayPieces(slices, of: movements, run: run, width: width) }
        } else {
            slices = movements.map { run.piece(for: $0) }
        }
        for (movement, slice) in zip(movements, slices) {
            guard let held = slice else { continue }
            let journey = held.journey
            journeyOfMovement[movement.id] = journey.id
            guard let result = results[journey.id], result.isConfident else { continue }
            guard let piece = held.piece else { replay.routeFirst.confidentWithoutPiece += 1; continue }
            pieces[movement.id] = piece
            // The baseline's own measure: the line through the positions as recorded.
            let direct = straight(movement.pointIDs)
            let stale = piece.placements.filter { $0.weakRule?.isStaleFix == true }.count
            let long = wrinkled(road: piece.distanceMeters, straight: direct)
            let infeasible = piece.distanceMeters > result.mode.ceilingMetersPerSecond * (movement.end.timeIntervalSince(movement.start) + 20)
            replay.routeFirst.coveredMovements += 1
            replay.routeFirst.pieceRoadMeters += piece.distanceMeters
            replay.routeFirst.pieceStraightMeters += direct
            if long { replay.routeFirst.pieceLongWrinkles += 1 }
            if long, stale > 0 { replay.routeFirst.pieceLongWithStaleFix += 1 }
            if infeasible { replay.routeFirst.pieceInfeasible += 1 }
            if long || infeasible {
                replay.routeFirst.pieceWrinkles += 1; pieceWrinkled.insert(movement.id)
                replay.wrinkleLines.append("J\(journey.id) \(result.mode.rawValue) \(result.evidence?.rawValue ?? "-") road=\(Int(piece.distanceMeters))m recordedLine=\(Int(direct))m "
                    + "t=\(Int(movement.end.timeIntervalSince(movement.start)))s photos=\(movement.pointIDs.count) staleFixes=\(stale)\(long ? " LONG" : "")\(infeasible ? " CANNOT" : "")"
                    + " ends=\(piece.placements.first?.basis.rawValue ?? "-")/\(piece.placements.last?.basis.rawValue ?? "-")")
            }
        }
        var baselineByJourney: [Int: (meters: Double, routeFirst: Double, movements: Int, geometry: [[GeoCoordinate]])] = [:]
        for movement in analysis.movements {
            switch (drawn[movement.id], pieces[movement.id]) {
            case (let line?, let piece?):
                replay.commonMovements += 1
                replay.commonBaselineMeters += line.option.path.distanceMeters
                replay.commonRouteFirstMeters += piece.distanceMeters
                if wrinkled(road: line.option.path.distanceMeters, straight: straight(line.proposal.points.map(\.id))) { replay.commonBaselineWrinkles += 1 }
                if pieceWrinkled.contains(movement.id) { replay.commonRouteFirstWrinkles += 1 }
                if let journey = journeyOfMovement[movement.id] {
                    var entry = baselineByJourney[journey] ?? (0, 0, 0, [])
                    entry.meters += line.option.path.distanceMeters; entry.routeFirst += piece.distanceMeters
                    entry.movements += 1; entry.geometry.append(line.option.path.geometry)
                    baselineByJourney[journey] = entry
                }
            case (_?, nil):
                replay.onlyBaseline += 1
                if let journey = journeyOfMovement[movement.id] {
                    if results[journey]?.isConfident == true { replay.onlyBaselineInConfident += 1 } else { replay.onlyBaselineNoConfident += 1 }
                } else { replay.onlyBaselineOutside += 1 }
            case (nil, let piece?):
                replay.onlyRouteFirst += 1
                replay.onlyRouteFirstMeters += piece.distanceMeters
                if newest[movement.id] == nil { replay.onlyRouteFirstNeverAttempted += 1 }
                if movement.kind == .gap { replay.onlyRouteFirstGapKind += 1 }
                if let journey = journeyOfMovement[movement.id], results[journey]?.evidence == .anchorsOnly {
                    replay.onlyRouteFirstAnchorsOnly += 1; replay.onlyRouteFirstAnchorsOnlyMeters += piece.distanceMeters
                }
            case (nil, nil): break
            }
        }
        for journey in journeys {
            guard let index = lineOfJourney[journey.id] else { continue }
            replay.journeyLines[index] += " base=\(baselineByJourney[journey.id]?.movements ?? 0)"
        }
        // Journeys the baseline drew nothing of: an even sample of them, for looking at.
        var newPictures = Set<Int>()
        let newlyDrawn = journeys.filter { results[$0.id]?.isConfident == true && baselineByJourney[$0.id] == nil }.map(\.id)
        if newPictureLimit > 0, !newlyDrawn.isEmpty {
            for slot in 0..<min(newPictureLimit, newlyDrawn.count) { newPictures.insert(newlyDrawn[slot * newlyDrawn.count / min(newPictureLimit, newlyDrawn.count)]) }
        }
        // The pictures, in the order they were always written: which ones is decided here, in turn.
        var pictureJobs: [(journey: RouteFirstJourney, baseline: [[GeoCoordinate]])] = []
        var pictures = 0
        for journey in journeys {
            guard let entry = baselineByJourney[journey.id], let route = results[journey.id]?.route else { continue }
            let removed = entry.meters > 1.3 * entry.routeFirst && entry.meters - entry.routeFirst > 300
            if removed {
                replay.removedDetours.append(.init(journey: journey.id, mode: journey.mode.rawValue, movements: entry.movements,
                    photos: journey.points.count, weakPhotos: journey.weak.count, baselineMeters: entry.meters, routeFirstMeters: entry.routeFirst,
                    photoOrderMeters: route.photoOrderMeters, elapsedSeconds: journey.elapsedSeconds))
            }
            guard pictureDirectory != nil, pictureJourneys.contains(journey.id) || (removed && pictures < pictureLimit) else { continue }
            pictures += 1
            pictureJobs.append((journey, entry.geometry))
        }
        if let pictureDirectory {
            for journey in journeys where (pictureJourneys.contains(journey.id) || newPictures.contains(journey.id)) && baselineByJourney[journey.id] == nil {
                pictureJobs.append((journey, []))
            }
            // A batch at a time: its networks are read here, in turn (they come from the library), the
            // pictures drawn side by side, and the files written in turn. A network that cannot be read
            // stops the writing after the pictures before it, as one picture after another did.
            let width = max(1, routingWorkers)
            for batch in stride(from: 0, to: pictureJobs.count, by: width) {
                var drawing: [(journey: RouteFirstJourney, baseline: [[GeoCoordinate]], network: RoadNetwork?)] = []
                var unreadable: (any Error)?
                for job in pictureJobs[batch..<min(batch + width, pictureJobs.count)] {
                    do { drawing.append((job.journey, job.baseline, try usedDataset[job.journey.id].map(network))) }
                    catch { unreadable = error; break }
                }
                let drawn = try ParallelWork.orderedMap(drawing, width: width, observesTask: false) { job in
                    Result { try Self.picture(journey: job.journey, result: results[job.journey.id], baseline: job.baseline, network: job.network) }
                }
                for (job, data) in zip(drawing, drawn) {
                    try FileManager.default.createDirectory(at: pictureDirectory, withIntermediateDirectories: true)
                    try data.get().write(to: pictureDirectory.appendingPathComponent("journey-\(job.journey.id).json"))
                }
                if let unreadable { throw unreadable }
            }
        }
        replay.routeFirst.wallSeconds = Date().timeIntervalSince(began)
        return replay
    }

    /// Offsets in metres from the journey's first position: no coordinate leaves the library.
    /// Under verification: the slices worked out on several threads must be the ones worked out one
    /// movement after another. A difference is looked at again before it is taken for a fault: both are
    /// worked out once more, and only a parallel form that still differs from a serial form two serial
    /// passes agree on stops the app. Nothing is compared once the task is cancelled.
    static func checkReplayPieces(_ parallel: [RouteFirstRowSelection.Held?], of movements: [MovementCandidate], run: RouteFirstRun, width: Int) {
        guard !Task.isCancelled else { return }
        let serial = movements.map { run.piece(for: $0) }
        if sameReplayPieces(parallel, serial) { return }
        guard !Task.isCancelled,
              let again = try? ParallelWork.orderedMap(movements, width: width, observesTask: false, { run.piece(for: $0) }) else { return }
        let serialAgain = movements.map { run.piece(for: $0) }
        guard !Task.isCancelled, sameReplayPieces(serial, serialAgain) else { return }
        precondition(sameReplayPieces(again, serialAgain), "route-first replay slices worked out ahead differ")
    }

    static func sameReplayPieces(_ a: [RouteFirstRowSelection.Held?], _ b: [RouteFirstRowSelection.Held?]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { x, y in
            switch (x, y) {
            case (nil, nil): true
            case let (x?, y?):
                x.journey == y.journey && x.piece == y.piece && x.last == y.last && x.evidence == y.evidence
                    && x.result?.mode == y.result?.mode && x.result?.isConfident == y.result?.isConfident
            default: false
            }
        }
    }

    /// One journey's picture, encoded: worked out from its values alone, so on any thread.
    private static func picture(journey: RouteFirstJourney, result: RouteFirstResult?, baseline: [[GeoCoordinate]],
                                network: RoadNetwork?) throws -> Data {
        struct Picture: Encodable {
            struct Photo: Encodable { let x: Double, y: Double, seconds: Double, weak: String?, placedX: Double?, placedY: Double?, basis: String? }
            let journey: Int, mode: String, outcome: String, evidence: String?
            let photos: [Photo]
            let routeFirst: [[Double]]
            let baseline: [[[Double]]]
            let ways: [[[Double]]]
        }
        let plane = RouteFirstPlane(origin: journey.start.observation.coordinate)
        func xy(_ coordinate: GeoCoordinate) -> [Double] { let p = plane.point(coordinate); return [p.x.rounded(), p.y.rounded()] }
        let placements = Dictionary((result?.placements ?? []).map { ($0.observationID, $0) }, uniquingKeysWith: { first, _ in first })
        let photos = journey.points.map { point -> Picture.Photo in
            let p = plane.point(point.coordinate), placed = placements[point.id]?.placed.map(plane.point)
            return .init(x: p.x.rounded(), y: p.y.rounded(), seconds: point.timestamp.timeIntervalSince(journey.start.observation.timestamp),
                weak: journey.weak[point.id]?.rawValue, placedX: placed?.x.rounded(), placedY: placed?.y.rounded(), basis: placements[point.id]?.basis.rawValue)
        }
        let route = result?.route?.geometry.map(xy) ?? []
        let everything = photos.map { [$0.x, $0.y] } + route + baseline.flatMap { $0.map(xy) }
        let xs = everything.map { $0[0] }, ys = everything.map { $0[1] }
        let margin = 400.0
        let box = ((xs.min() ?? 0) - margin, (xs.max() ?? 0) + margin, (ys.min() ?? 0) - margin, (ys.max() ?? 0) + margin)
        var ways: [[[Double]]] = []
        if let network {
            let mode = result?.mode ?? journey.mode
            for way in network.ways where !NetworkAccess.directions(tags: way.tags, mode: mode.roadMode).isEmpty || mode.transportMode != nil {
                let line = way.nodeIDs.compactMap { network.nodes[$0]?.coordinate }.map(xy)
                guard line.contains(where: { $0[0] >= box.0 && $0[0] <= box.1 && $0[1] >= box.2 && $0[1] <= box.3 }) else { continue }
                ways.append(line)
                if ways.count >= 20_000 { break }
            }
        }
        let picture = Picture(journey: journey.id, mode: (result?.mode ?? journey.mode).rawValue,
            outcome: result?.failure?.rawValue ?? (result == nil ? "no-network" : "confident"), evidence: result?.evidence?.rawValue, photos: photos, routeFirst: route, baseline: baseline.map { $0.map(xy) }, ways: ways)
        return try JSONEncoder().encode(picture)
    }
}

/// What the map draws by road for one trip, read the way the app reads it (`recallRoadCandidateLayers`,
/// `recallPresentation`). Counts, lengths and times only.
public struct RouteFirstRoadMeasure: Codable, Sendable {
    public struct Window: Codable, Sendable {
        /// Movements that overlap the window, and those of them drawn by road.
        public var movements = 0
        public var pieces = 0
        public var routeFirstPieces = 0
        public var roadMeters = 0.0
        /// The line through the recorded positions of the drawn movements, and of every movement in the window.
        public var drawnPhotoOrderMeters = 0.0
        public var photoOrderMeters = 0.0
        public var wrinkledPieces = 0
        /// The farthest one piece ends from where the next begins, among pieces that follow each other.
        public var largestGapMeters = 0.0
        public var gaps: [Double] = []
        /// One line a piece: seconds from the window's start, length, recorded line. No coordinates.
        public var lines: [String] = []
    }
    public var movements = 0
    /// Movements the road plan routes: at least two positions more than 100 m apart, in a time roads can cover.
    public var routable = 0
    public var drawn = 0
    public var drawnRouteFirst = 0
    public var drawnAnchorsOnly = 0
    public var drawnMeters = 0.0
    public var drawnStraightMeters = 0.0
    /// Drawn roads more than 1.5 times the line through their recorded positions and at least 300 m longer.
    public var wrinkled = 0
    public var wrinkledRouteFirst = 0
    /// Routable movements with no road line.
    public var routableWithoutRoad = 0
    /// Photos two consecutive drawn roads meet at, and those where the one ends more than 15 m from
    /// where the other begins.
    public var sharedPhotos = 0
    public var splitSnaps = 0
    /// Photos the map stands away from their recorded position, on a drawn road.
    public var photosMoved = 0
    public var movedMedianMeters = 0.0
    public var movedMaximumMeters = 0.0
    public var photosMovedByTime = 0
    public var movedByTimeMaximumMeters = 0.0
    public var firmMovedMaximumMeters = 0.0
    /// Road lines joined to the photo taken at an end, and those of them whose end is more than 100 m
    /// from that photo (drawn as an unconfirmed connection, never as road); the longest join still
    /// drawn as inferred.
    public var joins = 0
    public var longJoins = 0
    public var longJoinsRouteFirst = 0
    public var inferredJoinMaximumMeters = 0.0
    public var roadProposalRows = 0
    public var routeFirstRows = 0
    /// Road guesses the map leaves out because a train ride covers their time: not counted as drawn.
    public var hiddenUnderRail = 0
    /// Lines drawn as a flight, unconfirmed lines of 50 km or more, and ground legs drawn to or from an
    /// airport beside a flight (`RecallConnectorBuilder.airportLegs`).
    public var flights = 0
    public var longUnknown = 0
    public var airportLegs = 0
    public var readSeconds = 0.0
    public var window: Window?
}

extension LibrarySession {
    /// What the trip map draws, read the way the app reads it: the road line of each movement, the
    /// connections between the photos (`RecallConnectorBuilder`) and the train rides. Nil without a current analysis.
    struct RecallDrawing {
        let workspace: TripWorkspace
        let analysis: TripAnalysis
        let routing: RoutingSnapshot
        let proposals: [UUID: RoadRouteProposal]
        let observations: [UUID: TrackObservation]
        let routable: Set<UUID>
        let byMovement: [UUID: RecallMapLayer]
        let hiddenUnderRail: Int
        let rides: [RecallRailLine]
        let held: [UUID: RoadPositionAdjustment]
        let points: [RecallConnectorBuilder.Point]
        let links: [RecallConnector]
        let routeFirstSpans: Set<String>
        let readSeconds: Double
    }

    func recallDrawing(tripID: UUID, automaticChoice: Bool = true, earlierRoadFallback: Bool = true) throws -> RecallDrawing? {
        let began = Date()
        let presentation = try recallPresentation(tripID: tripID, automaticRoadChoice: automaticChoice)
        let workspace = presentation.workspace
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale else { return nil }
        let routing = try routingSnapshot(tripID: tripID, analysisID: analysis.id)
        let modes = try acceptedRecallMovementModes(workspace: workspace)
        let layers = try recallRoadCandidateLayers(workspace: workspace, coverageInput: (routing, []), acceptedModes: modes,
            automaticChoice: automaticChoice, routeFirstFallback: earlierRoadFallback ? .earlierRoad : .nothing, onUnavailableSource: { _ in })
        let readSeconds = Date().timeIntervalSince(began)
        let observations = Dictionary(workspace.observations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let proposals = Dictionary(routing.proposals.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let routable = Set(try recallRoadRoutingPlan(workspace: workspace, acceptedModes: modes).tasks.map(\.movementID))
        // The map leaves out a road guess whose time a train ride covers (`RecallTripMapView.dayLayers`).
        let rides = try recallRailLines(tripID: tripID).filter { $0.end > $0.start && $0.geometry.count >= 2 }
        var byMovement: [UUID: RecallMapLayer] = [:], hiddenUnderRail = 0
        for layer in layers where layer.geometry.count >= 2 {
            guard let movement = layer.movementID, byMovement[movement] == nil else { continue }
            if layer.kind == .unreviewedHypothesis, rides.contains(where: { $0.start <= layer.start.addingTimeInterval(60) && $0.end >= layer.end.addingTimeInterval(-60) }) {
                hiddenUnderRail += 1; continue
            }
            byMovement[movement] = layer
        }
        // The points the trip map joins its lines to: a photo stands at its estimate when its own reading
        // was set aside, on its drawn road when a road moved it, else where it records; a set-aside
        // reading with no estimate is left out unless the owner keeps it; raw records shape the links.
        let trusted = try trustedRecordedPhotoIDs(tripID: tripID)
        let records = Dictionary(try database.photos().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var estimates = PhotoFixFusion.placements(workspace.photos, trusted: trusted) { records[$0]?.metadata }
        let stale = PhotoFixFusion.setAside(workspace.photos.compactMap { photo -> PhotoFixFusion.Fix? in
            guard photo.locationBasis == .embedded, let time = photo.time, let coordinate = photo.coordinate else { return nil }
            return .init(id: photo.id, time: time, coordinate: coordinate, camera: records[photo.id]?.metadata.camera ?? "",
                accuracyMeters: records[photo.id]?.metadata.horizontalPositioningErrorMeters)
        })
        var held: [UUID: RoadPositionAdjustment] = [:]
        // A photo with an estimate stands on its drawn route instead where the route put it by its time.
        let byRoute = RecallPhotoDisplayPosition.placedOnRouteByTime(presentation.map.photoPositionAdjustments, estimated: Set(estimates.keys))
        for id in byRoute { estimates[id] = nil }
        for photo in workspace.photos where estimates[photo.id] == nil {
            held[photo.id] = RecallPhotoDisplayPosition.current(presentation.map.photoPositionAdjustments[photo.id], for: photo, trusted: trusted.contains(photo.id))
        }
        let photoPoints = workspace.photos.compactMap { photo -> RecallConnectorBuilder.Point? in
            let pinned = trusted.contains(photo.id)
            guard let time = photo.time, let coordinate = estimates[photo.id] ?? held[photo.id]?.placed ?? photo.coordinate, !coordinate.isNullIsland,
                  pinned || estimates[photo.id] != nil || !stale.contains(photo.id) else { return nil }
            return .init(time: time, coordinate: coordinate, pinned: pinned)
        }
        let points = photoPoints + RecallConnectorBuilder.trackWaypoints(photos: photoPoints, track: workspace.observations
            .filter { $0.origin.isTrackEvidence }.map { .init(time: $0.timestamp, coordinate: $0.coordinate, accuracyMeters: $0.accuracyMeters) })
        let routeFirstSpans = Set(byMovement.values.filter { $0.roadProposalID.flatMap { proposals[$0] }?.isRouteFirst == true }
            .map { "\($0.start.timeIntervalSince1970):\($0.end.timeIntervalSince1970)" })
        let links = RecallConnectorBuilder.connectors(points: points, covers: byMovement.values.map({
            .init(start: $0.start, end: $0.end, first: $0.geometry[0], last: $0.geometry[$0.geometry.count - 1])
        }) + rides.map({ .init(start: $0.start, end: $0.end, first: $0.geometry[0], last: $0.geometry[$0.geometry.count - 1]) }),
            infersFlights: !workspace.unusedModes.contains(.flight), grounded: workspace.flightlessDays,
            airports: try flightAirports(tripID: tripID))
        return RecallDrawing(workspace: workspace, analysis: analysis, routing: routing, proposals: proposals, observations: observations,
            routable: routable, byMovement: byMovement, hiddenUnderRail: hiddenUnderRail, rides: rides, held: held, points: points,
            links: links, routeFirstSpans: routeFirstSpans, readSeconds: readSeconds)
    }

    /// - Parameters:
    ///   - automaticChoice: off reads the saved roads as they were chosen before route-first slices.
    ///   - earlierRoadFallback: whether a movement whose journey has no confident road may draw the road
    ///     matched for it alone (when that is not a wrinkle).
    ///   - window: a stretch of the trip to describe piece by piece.
    public func measureRecallRoads(tripID: UUID, automaticChoice: Bool = true, earlierRoadFallback: Bool = true,
                                   window: DateInterval? = nil) throws -> RouteFirstRoadMeasure {
        guard let drawing = try recallDrawing(tripID: tripID, automaticChoice: automaticChoice, earlierRoadFallback: earlierRoadFallback) else {
            return RouteFirstRoadMeasure()
        }
        let analysis = drawing.analysis, routing = drawing.routing, proposals = drawing.proposals, observations = drawing.observations
        let byMovement = drawing.byMovement, held = drawing.held, points = drawing.points, links = drawing.links
        let routable = drawing.routable, routeFirstSpans = drawing.routeFirstSpans
        var measure = RouteFirstRoadMeasure()
        measure.readSeconds = drawing.readSeconds
        measure.roadProposalRows = routing.proposals.count
        measure.routeFirstRows = routing.proposals.filter(\.isRouteFirst).count
        measure.movements = analysis.movements.count
        measure.routable = routable.count
        measure.hiddenUnderRail = drawing.hiddenUnderRail
        func length(_ line: [GeoCoordinate]) -> Double { zip(line, line.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) } }
        func straight(_ ids: [UUID]) -> Double { RouteFirstRoads.straightMeters(ids.compactMap { observations[$0] }) }
        let photoTimes = Set(points.map(\.time))
        let takeOffs = Set(links.filter { $0.kind == .flight }.map(\.start)), landings = Set(links.filter { $0.kind == .flight }.map(\.end))
        for link in links where !link.id.hasPrefix("join:") {
            if link.kind == .flight { measure.flights += 1 }
            if link.kind == .unknown, link.parts.reduce(0.0, { $0 + length($1) }) >= 50_000 { measure.longUnknown += 1 }
            // A leg to or from an airport ends where the flight starts or ends, at a time no photo or record has.
            if link.kind == .photoOrder, (takeOffs.contains(link.end) && !photoTimes.contains(link.end))
                || (landings.contains(link.start) && !photoTimes.contains(link.start)) { measure.airportLegs += 1 }
        }
        for join in links where join.id.hasPrefix("join:") {
            measure.joins += 1
            let meters = join.parts.reduce(0.0) { $0 + length($1) }
            if join.kind == .unknown {
                measure.longJoins += 1
                if routeFirstSpans.contains(where: { join.id.hasSuffix(":" + $0) }) { measure.longJoinsRouteFirst += 1 }
            } else { measure.inferredJoinMaximumMeters = max(measure.inferredJoinMaximumMeters, meters) }
        }
        var ends: [UUID: [(start: Bool, at: GeoCoordinate)]] = [:]
        var windowed: [(movement: MovementCandidate, layer: RecallMapLayer?)] = []
        for movement in analysis.movements {
            let layer = byMovement[movement.id]
            if let window, movement.start < window.end, movement.end > window.start { windowed.append((movement, layer)) }
            guard let layer else { continue }
            let road = length(layer.geometry), direct = straight(layer.observationIDs)
            let slice = layer.roadProposalID.flatMap { proposals[$0] }
            measure.drawn += 1; measure.drawnMeters += road; measure.drawnStraightMeters += direct
            if slice?.isRouteFirst == true {
                measure.drawnRouteFirst += 1
                if slice?.options.first?.path.method.contains("no photo between") == true { measure.drawnAnchorsOnly += 1 }
            }
            if RouteFirstRoads.isWrinkle(roadMeters: road, straightMeters: direct) {
                measure.wrinkled += 1
                if slice?.isRouteFirst == true { measure.wrinkledRouteFirst += 1 }
            }
            if let first = layer.observationIDs.first, let last = layer.observationIDs.last, first != last {
                ends[first, default: []].append((true, layer.geometry[0]))
                ends[last, default: []].append((false, layer.geometry[layer.geometry.count - 1]))
            }
        }
        measure.routableWithoutRoad = routable.filter { byMovement[$0] == nil }.count
        for meeting in ends.values {
            guard let arrival = meeting.first(where: { !$0.start }), let departure = meeting.first(where: \.start) else { continue }
            measure.sharedPhotos += 1
            if GeoMath.distance(arrival.at, departure.at) > 15 { measure.splitSnaps += 1 }
        }
        // The photos the map stands on a drawn road, and why each was put there.
        var basis: [UUID: RouteFirstPlacement.Basis] = [:]
        for layer in byMovement.values {
            for move in layer.roadProposalID.flatMap({ proposals[$0] })?.positionAdjustments ?? [] where move.basis != nil { basis[move.observationID] = move.basis }
        }
        var moved: [Double] = []
        for move in held.values {
            moved.append(move.movedMeters)
            if basis[move.observationID] == .timeInterpolated {
                measure.photosMovedByTime += 1
                measure.movedByTimeMaximumMeters = max(measure.movedByTimeMaximumMeters, move.movedMeters)
            } else { measure.firmMovedMaximumMeters = max(measure.firmMovedMaximumMeters, move.movedMeters) }
        }
        measure.photosMoved = moved.count
        measure.movedMedianMeters = moved.isEmpty ? 0 : moved.sorted()[moved.count / 2]
        measure.movedMaximumMeters = moved.max() ?? 0
        if let window {
            var described = RouteFirstRoadMeasure.Window()
            var previous: RecallMapLayer?
            for (movement, layer) in windowed.sorted(by: { ($0.movement.start, $0.movement.id.uuidString) < ($1.movement.start, $1.movement.id.uuidString) }) {
                described.movements += 1
                described.photoOrderMeters += straight(movement.pointIDs)
                guard let layer else {
                    described.lines.append("t=+\(Int(movement.start.timeIntervalSince(window.start)))s..+\(Int(movement.end.timeIntervalSince(window.start)))s no road line recordedLine=\(Int(straight(movement.pointIDs)))m photos=\(movement.pointIDs.count)")
                    previous = nil; continue
                }
                let road = length(layer.geometry), direct = straight(layer.observationIDs)
                let slice = layer.roadProposalID.flatMap { proposals[$0] }
                described.pieces += 1; described.roadMeters += road; described.drawnPhotoOrderMeters += direct
                if slice?.isRouteFirst == true { described.routeFirstPieces += 1 }
                let wrinkle = RouteFirstRoads.isWrinkle(roadMeters: road, straightMeters: direct)
                if wrinkle { described.wrinkledPieces += 1 }
                var gapText = ""
                if let previous, previous.end == layer.start {
                    let gap = GeoMath.distance(previous.geometry[previous.geometry.count - 1], layer.geometry[0])
                    described.gaps.append(gap); described.largestGapMeters = max(described.largestGapMeters, gap)
                    gapText = " gapFromPrevious=\(String(format: "%.1f", gap))m"
                }
                described.lines.append("t=+\(Int(layer.start.timeIntervalSince(window.start)))s..+\(Int(layer.end.timeIntervalSince(window.start)))s "
                    + "\(slice?.isRouteFirst == true ? "route-first" : "per-movement") \(layer.roadMode?.rawValue ?? "-") road=\(Int(road))m recordedLine=\(Int(direct))m photos=\(layer.observationIDs.count)"
                    + "\(wrinkle ? " WRINKLE" : "")\(gapText)")
                previous = layer
            }
            measure.window = described
        }
        return measure
    }

    /// The route computation as it ran before route-first: every road task of the trip's plan, area by
    /// area, as the app asks for them, `batch` hops a call (the app asks `roadBatchLimit`, which pays the
    /// reads and checks of a call an eighth as often). Returns the tasks asked and the roads that fit their time.
    public func computeMovementRoads(tripID: UUID, batch: Int = 16) throws -> (tasks: Int, attempts: Int, fitting: Int) {
        let plan = try prepareRegionalRecallRoadRouting(tripID: tripID)
        var pending = Set(plan.assignments.map { $0.task.id }), attempts = 0, fitting = 0
        let assigned = Set(plan.assignments.flatMap(\.datasetIDs))
        for datasetID in plan.datasetOrder where assigned.contains(datasetID) {
            let requests = plan.assignments.filter { $0.datasetIDs.contains(datasetID) && pending.contains($0.task.id) }.map(\.task)
            for offset in stride(from: 0, to: requests.count, by: max(1, batch)) {
                try Task.checkCancellation()
                let slice = Array(requests[offset..<min(offset + max(1, batch), requests.count)])
                attempts += slice.count
                for proposal in try proposeRegionalRecallRoadRoutes(plan: plan, datasetID: datasetID, tasks: slice)
                    where proposal.unknownReason == nil && proposal.options.contains(where: { $0.path.feasibleUnderProfile == true }) {
                    guard let task = slice.first(where: { $0.movementID == proposal.movementID && $0.mode == proposal.mode }) else { continue }
                    if pending.remove(task.id) != nil { fitting += 1 }
                }
            }
        }
        return (plan.assignments.count, attempts, fitting)
    }
}

/// One day of a trip as the map draws it: the straight lines it draws (unconfirmed connections, and
/// photo-order lines drawn with no road) and the car roads that leave a main road for minor ones and
/// come back to it with no photo along the minor stretch. Counts, lengths and local times only.
public struct RecallDayAudit: Codable, Sendable {
    public var day = 0
    public var date = ""
    public var unknown = 0
    public var unknownMeters = 0.0
    public var longestUnknownMeters = 0.0
    /// Photo-order lines of 300 m or more drawn straight, with no road under them.
    public var straightDashed = 0
    public var straightDashedMeters = 0.0
    public var flights = 0
    public var roads = 0
    public var roadMeters = 0.0
    public var drivingRoads = 0
    /// Car roads whose ways could not all be read (their areas are gone): not looked at for detours.
    public var drivingUnchecked = 0
    /// Minor stretches between two main-road stretches with no photo near them, and those of them
    /// that come back to the same main road (same ref or name).
    public var detours = 0
    public var sameRoadDetours = 0
    public var detourMeters = 0.0
    /// Movements the road plan routes that have no road line.
    public var routableWithoutRoad = 0
    public var lines: [String] = []
}

extension LibrarySession {
    static let mainRoads: Set<String> = ["motorway", "motorway_link", "trunk", "trunk_link", "primary", "primary_link"]

    /// Every day of a trip, read the way the map draws it (`recallDrawing`), with the days the app shows
    /// (`TripTravelChronology`).
    public func auditRecallDays(tripID: UUID, timeZones: WorldTimeZoneIndex) throws -> [RecallDayAudit] {
        guard let drawing = try recallDrawing(tripID: tripID) else { return [] }
        let workspace = drawing.workspace
        let days = try TripTravelChronology.build(workspace: workspace, index: timeZones).days
        guard !days.isEmpty else { return [] }
        var audits = days.map { day -> RecallDayAudit in var audit = RecallDayAudit(); audit.day = day.number; audit.date = day.displayDate; return audit }
        let fallback = workspace.revision.trip.timeZoneID
        func dayIndex(_ time: Date) -> Int {
            days.firstIndex { $0.contains(time) } ?? (time < days[0].interval.start ? 0 : days.count - 1)
        }
        func clock(_ time: Date) -> String {
            let formatter = ZoneFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "HH:mm"
            formatter.timeZone = TimeZone(identifier: days[dayIndex(time)].timeZoneID(at: time, fallback: fallback)) ?? .gmt
            return formatter.string(from: time)
        }
        func length(_ line: [GeoCoordinate]) -> Double { zip(line, line.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) } }
        func km(_ meters: Double) -> String { String(format: "%.1fkm", meters / 1000) }

        // Why a straight line is drawn where it is: what the analysis and the road search hold for its time.
        let triedByMovement = Dictionary(grouping: drawing.routing.proposals, by: \.movementID)
        func cause(_ start: Date, _ end: Date, _ meters: Double) -> String {
            let speed = meters / 1000 / (max(end.timeIntervalSince(start), 60) / 3600)
            let speedText = " speed=\(Int(speed))km/h"
            let overlapping = drawing.analysis.movements.filter { $0.start < end && $0.end > start }
            guard !overlapping.isEmpty else { return " cause=no-movement" + speedText }
            let modes = Set(overlapping.compactMap { $0.modeAlternatives.first?.rawValue }).sorted().joined(separator: "+")
            let routable = overlapping.filter { drawing.routable.contains($0.id) }
            guard !routable.isEmpty else { return " cause=not-routable modes=\(modes.isEmpty ? "-" : modes)" + speedText }
            let tried = routable.flatMap { triedByMovement[$0.id] ?? [] }
            guard !tried.isEmpty else { return " cause=never-tried modes=\(modes)" + speedText }
            guard tried.contains(where: { !$0.options.isEmpty }) else {
                let reasons = Set(tried.compactMap(\.unknownReason)).sorted().joined(separator: "|")
                return " cause=no-route modes=\(modes) reasons=\(reasons.isEmpty ? "-" : reasons)" + speedText
            }
            // Which of the drawing's filters each road with a line meets: the movement's current slice or an
            // earlier road, fitting the photo times, timed for the current photos, partial, and whether a
            // layer is drawn for the movement at all (then only part of the link's time is covered).
            let slices = Self.currentRouteFirstRows(drawing.routing.proposals)
            let flags = Set(tried.filter { !$0.options.isEmpty }.map { proposal -> String in
                let kind = proposal.isRouteFirst ? (slices[proposal.movementID]?.id == proposal.id ? "slice" : "oldslice") : "earlier"
                let fits = proposal.options.contains { $0.path.feasibleUnderProfile == true } ? "fits" : "unfit"
                return [kind, fits, proposal.hasCurrentTiming ? "timed" : "stale", proposal.isPartial ? "partial" : "whole",
                        proposal.mode.rawValue, drawing.routing.review(for: proposal.id) == nil ? "" : "reviewed"]
                    .filter { !$0.isEmpty }.joined(separator: "/")
            }).sorted().joined(separator: ",")
            let drawn = routable.compactMap { drawing.byMovement[$0.id] }
            let layerText = drawn.isEmpty ? " layer=none" : " layer=" + drawn.map { "\(clock($0.start))-\(clock($0.end))" }.joined(separator: ",")
            return " cause=road-not-drawn modes=\(modes) roads=\(flags)" + layerText + speedText
        }
        for link in drawing.links {
            let meters = link.parts.reduce(0.0) { $0 + length($1) }
            let index = dayIndex(link.start)
            switch link.kind {
            case .flight: audits[index].flights += 1
            case .unknown where meters >= 100:
                audits[index].unknown += 1; audits[index].unknownMeters += meters
                audits[index].longestUnknownMeters = max(audits[index].longestUnknownMeters, meters)
                audits[index].lines.append("\(clock(link.start))-\(clock(link.end)) UNCONFIRMED \(km(meters))\(link.id.hasPrefix("join:") ? " (road end to photo)" : "")"
                    + cause(link.start, link.end, meters))
            case .photoOrder where meters >= 300:
                audits[index].straightDashed += 1; audits[index].straightDashedMeters += meters
                audits[index].lines.append("\(clock(link.start))-\(clock(link.end)) STRAIGHT-DASHED \(km(meters)) photos=\(link.waypoints.count)"
                    + cause(link.start, link.end, meters))
            default: break
            }
        }
        for movement in drawing.analysis.movements where drawing.routable.contains(movement.id) && drawing.byMovement[movement.id] == nil {
            audits[dayIndex(movement.start)].routableWithoutRoad += 1
        }

        // Car roads: the class, ref and name of each way they run on, read from the areas they were found in.
        var driving: [(layer: RecallMapLayer, path: NetworkPath, areas: [UUID])] = []
        for layer in drawing.byMovement.values {
            let index = dayIndex(layer.start)
            audits[index].roads += 1; audits[index].roadMeters += length(layer.geometry)
            guard layer.roadMode == .driving, let proposal = layer.roadProposalID.flatMap({ drawing.proposals[$0] }),
                  let option = proposal.options.first(where: { $0.path.geometry.first.map { GeoMath.distance($0, layer.geometry[0]) < 5 } ?? false })
                    ?? proposal.options.first else { continue }
            audits[index].drivingRoads += 1
            driving.append((layer, option.path, [proposal.datasetID] + (proposal.otherAreas ?? []).map(\.id)))
        }
        let datasets = Dictionary(try networkDatasets().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var wanted: [UUID: Set<Int64>] = [:]
        for entry in driving { for area in entry.areas { wanted[area, default: []].formUnion(entry.path.wayIDs) } }
        struct WayFacts: Sendable { let main: Bool; let ref: String; let name: String }
        var facts: [Int64: WayFacts] = [:]
        let order = wanted.keys.sorted { $0.uuidString < $1.uuidString }
        // Read serially, parsed on every core, a few areas at a time so only their ways' facts are kept.
        for batch in stride(from: 0, to: order.count, by: max(1, routingWorkers)).map({ Array(order[$0..<min(order.count, $0 + max(1, routingWorkers))]) }) {
            try Task.checkCancellation()
            let inputs = batch.compactMap { id -> (Data, NetworkDataset, Set<Int64>)? in
                guard let dataset = datasets[id], let bytes = try? rawNetwork(source: dataset) else { return nil }
                return (bytes, dataset, wanted[id] ?? [])
            }
            let parsed = try ParallelWork.orderedMap(inputs, width: routingWorkers) { input -> [Int64: WayFacts] in
                guard let network = try? OSMNetworkParser.parse(input.0, includeTransportWays: input.1.includesTransportWays ?? false) else { return [:] }
                var found: [Int64: WayFacts] = [:]
                for way in network.ways where input.2.contains(way.id) {
                    found[way.id] = WayFacts(main: Self.mainRoads.contains(way.tags["highway"] ?? ""), ref: way.tags["ref"] ?? "", name: way.tags["name"] ?? "")
                }
                return found
            }
            for found in parsed { facts.merge(found) { first, _ in first } }
        }

        for entry in driving {
            let path = entry.path, index = dayIndex(entry.layer.start)
            guard path.wayIDs.count == path.geometry.count - 1, path.wayIDs.allSatisfy({ facts[$0] != nil }) else {
                audits[index].drivingUnchecked += 1; continue
            }
            // Stretches of main and minor road in order: (main, metres, first edge, last edge).
            var runs: [(main: Bool, meters: Double, first: Int, last: Int)] = []
            for edge in path.wayIDs.indices {
                let main = facts[path.wayIDs[edge]]!.main
                let meters = GeoMath.distance(path.geometry[edge], path.geometry[edge + 1])
                if let last = runs.last, last.main == main { runs[runs.count - 1].meters += meters; runs[runs.count - 1].last = edge }
                else { runs.append((main, meters, edge, edge)) }
            }
            let photos = entry.layer.observationIDs.compactMap { drawing.held[$0]?.placed ?? drawing.observations[$0]?.coordinate }
            for position in runs.indices.dropFirst().dropLast() {
                let minor = runs[position], before = runs[position - 1], after = runs[position + 1]
                guard !minor.main, before.main, after.main, before.meters >= 1_000, after.meters >= 1_000, (300...15_000).contains(minor.meters) else { continue }
                let stretch = Array(path.geometry[minor.first...(minor.last + 1)])
                // A photo by the minor stretch is a reason to be on it.
                guard !photos.contains(where: { photo in stretch.contains { GeoMath.distance($0, photo) <= 250 } }) else { continue }
                let left = facts[path.wayIDs[before.last]]!, rejoined = facts[path.wayIDs[after.first]]!
                let same = (!left.ref.isEmpty && left.ref == rejoined.ref) || (!left.name.isEmpty && left.name == rejoined.name)
                audits[index].detours += 1; audits[index].detourMeters += minor.meters
                if same { audits[index].sameRoadDetours += 1 }
                let road = left.ref.isEmpty ? left.name : left.ref
                audits[index].lines.append("\(clock(entry.layer.start))-\(clock(entry.layer.end)) DETOUR minor=\(km(minor.meters)) chord=\(km(GeoMath.distance(stretch[0], stretch[stretch.count - 1]))) "
                    + "\(same ? "back onto the same road" : "onto another main road") \(road.isEmpty ? "" : "(\(road))")")
            }
        }
        return audits
    }
}
