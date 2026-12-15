import Foundation
import JourneyCore

/// Replays trips of a library copy through today's stored roads and through the route-first matcher,
/// and prints the comparison. Without `--compute` it reads the library only. With it, it runs the app's
/// own route-first computation and saves its roads, so run it on a copy, never on the library in use.
/// `--window` names a day of the trip and two clock times in the trip's own time zone; the movements
/// that overlap it are listed piece by piece. `--analyze` first analyses the trip again as the app's
/// route computation does when it starts; `--movement-roads` runs the roads matched move by move, then
/// those of the moves the owner gave a mode (`--hop-batch` hops a call: 16 unless told, the app asks
/// `LibrarySession.roadBatchLimit`). `--owner-roads` runs only the latter; with `--road-store`
/// they take ground from that offline road store as the app does, and so do automatic long drives the
/// areas kept cannot join (`LibrarySession.proposeWiderGroundRoad`). `--map-areas` takes the map areas the
/// trip still lacks as the app's 지도 받기 takes them without asking: from the offline map and the hosted
/// road pack (or the stand-in the environment names, `HostedRoadPackHost.StandIn`), never from the public
/// server; areas neither gives are counted as not asked for.
enum RouteFirstReplayCommand {
    /// `arguments`: library, trip number (in order of start) or `all`, then `parameter=value` overrides
    /// of `RouteFirstParameters` and the options in the usage text.
    static func run(_ arguments: [String]) async throws {
        guard arguments.count >= 2 else { throw JourneyTool.ToolError.usage }
        var overrides: [String: String] = [:], json = false, journeys = false, splits = true
        var pictures: URL?, pictureLimit = 0, pictureJourneys = Set<Int>(), newPictures = 0
        var ownerRoads = false, roadStore: OfflineRoadStore?, mapAreas = false
        var hopBatch = 16
        var compute = false, movementRoads = false, analyze = false, window: (day: Int, from: Int, to: Int)?, workers: Int?, airports: URL?, auditZones: URL?
        func minutes(_ text: String) -> Int? {
            let parts = text.split(separator: ":").compactMap { Int($0) }
            return parts.count == 2 ? parts[0] * 60 + parts[1] : nil
        }
        var index = 2
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--json" { json = true }
            else if argument == "--journeys" { journeys = true }
            else if argument == "--no-split" { splits = false }
            else if argument == "--compute" { compute = true }
            else if argument == "--movement-roads" { movementRoads = true }
            else if argument == "--hop-batch", index + 1 < arguments.count, let count = Int(arguments[index + 1]), (1...LibrarySession.roadBatchLimit).contains(count) {
                hopBatch = count; index += 1
            }
            else if argument == "--analyze" { analyze = true }
            else if argument == "--owner-roads" { ownerRoads = true }
            else if argument == "--map-areas" { mapAreas = true }
            else if argument == "--road-store", index + 1 < arguments.count {
                roadStore = try OfflineRoadStore.open(URL(fileURLWithPath: arguments[index + 1])); index += 1
            }
            else if argument == "--window", index + 3 < arguments.count, let day = Int(arguments[index + 1]),
                    let from = minutes(arguments[index + 2]), let to = minutes(arguments[index + 3]) {
                window = (day, from, to); index += 3
            } else if argument == "--pictures", index + 2 < arguments.count, let limit = Int(arguments[index + 2]) {
                pictures = URL(fileURLWithPath: arguments[index + 1], isDirectory: true); pictureLimit = limit; index += 2
            } else if argument == "--audit-days", index + 1 < arguments.count {
                auditZones = URL(fileURLWithPath: arguments[index + 1], isDirectory: true); index += 1
            } else if argument == "--airports", index + 1 < arguments.count {
                airports = URL(fileURLWithPath: arguments[index + 1]); index += 1
            } else if argument == "--workers", index + 1 < arguments.count, let count = Int(arguments[index + 1]), count >= 1 {
                workers = count; index += 1
            } else if argument == "--pictures-new", index + 1 < arguments.count, let limit = Int(arguments[index + 1]) {
                newPictures = limit; index += 1
            } else if argument == "--picture-journeys", index + 1 < arguments.count {
                pictureJourneys = Set(arguments[index + 1].split(separator: ",").compactMap { Int($0) }); index += 1
            } else if let equals = argument.firstIndex(of: "=") {
                overrides[String(argument[..<equals])] = String(argument[argument.index(after: equals)...])
            } else { throw JourneyTool.ToolError.usage }
            index += 1
        }
        let parameters = try parameters(overrides)
        // The integrity check runs beside the work; nothing is printed before it found the library intact.
        let libraryURL = URL(fileURLWithPath: arguments[0])
        let library = try compute || analyze || movementRoads || ownerRoads || mapAreas ? LibrarySession.openCheckingBehind(at: libraryURL) : LibrarySession.openReadingOnly(at: libraryURL)
        // How many threads the road matching uses; 1 matches one hop after another, as the reference.
        if let workers { await library.useRoutingWorkers(workers) }
        // The app's bundled airport catalog (its Airports.json), as the app hands it to the library.
        if let airports {
            let catalog = try AirportCatalog(data: Data(contentsOf: airports))
            await library.useAirports { catalog }
        }
        let trips = try await library.routeFirstReplayTrips()
        let chosen: [Int]
        if arguments[1] == "all" { chosen = Array(trips.indices) }
        else {
            chosen = arguments[1].split(separator: ",").compactMap { Int($0) }
            guard !chosen.isEmpty, chosen.allSatisfy(trips.indices.contains) else { throw JourneyTool.ToolError.usage }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        if let auditZones {
            // Every day of the chosen trips as the map draws them (the app's TimeZones resource folder).
            let zones = try WorldTimeZoneIndex.expanded(compressed: auditZones.appendingPathComponent("WorldTimeZones.jtz.lzfse"),
                manifest: auditZones.appendingPathComponent("Manifest.json"))
            for number in chosen {
                let days = try await library.auditRecallDays(tripID: trips[number].id, timeZones: zones)
                try await library.confirmIntact()
                for day in days {
                    if json { print("trip \(number) " + String(decoding: try encoder.encode(day), as: UTF8.self)); continue }
                    print("trip \(number) day \(day.day) \(day.date): unconfirmed=\(day.unknown) (\(String(format: "%.1f", day.unknownMeters / 1000))km, longest \(String(format: "%.1f", day.longestUnknownMeters / 1000))km) "
                        + "straightDashed=\(day.straightDashed) (\(String(format: "%.1f", day.straightDashedMeters / 1000))km) roads=\(day.roads) (\(String(format: "%.1f", day.roadMeters / 1000))km) "
                        + "driving=\(day.drivingRoads) unchecked=\(day.drivingUnchecked) detours=\(day.detours) sameRoad=\(day.sameRoadDetours) (\(String(format: "%.1f", day.detourMeters / 1000))km) "
                        + "flights=\(day.flights) routableWithoutRoad=\(day.routableWithoutRoad)")
                    day.lines.forEach { print("    " + $0) }
                }
            }
            return
        }
        for number in chosen {
            if analyze {
                // The whole-trip analysis as the app's route computation begins it.
                let started = Date()
                _ = try await library.recoverPhotoGPSAccuracy(tripID: trips[number].id)
                _ = try await library.assumeTripTimeZoneForUnzonedPhotos(tripID: trips[number].id)
                let analysis = try await library.analyzeTrip(tripID: trips[number].id, photoEvidence: .exifGPSAndCorrections)
                try await library.confirmIntact()
                print("trip \(number) analysed: movements=\(analysis.movements.count) visits=\(analysis.visits.count) wall=\(String(format: "%.1f", Date().timeIntervalSince(started)))s")
                if !movementRoads, !ownerRoads, !compute, !mapAreas { continue }
            }
            if mapAreas {
                // Where the app takes areas from now, with the public server left out whatever Settings say.
                let source = await OpenStreetMapAreaSource.currentWithin().withoutPublicServer()
                let started = Date()
                let estimate = try await library.openStreetMapFetchEstimate(tripID: trips[number].id, source: source)
                let taken = try await library.fetchOpenStreetMapAreas(tripID: trips[number].id, source: source)
                try await library.confirmIntact()
                let pack = source.pack.map { "\($0.base.absoluteString)/\($0.packID.prefix(12))…" } ?? "none"
                print("trip \(number) map areas: lacking=\(estimate?.areas ?? 0) heldByStoreOrPack=\(estimate?.local ?? 0) kept=\(taken.added) "
                    + "fromStore=\(taken.local) fromPack=\(taken.hosted) notAsked=\(taken.skipped) failed=\(taken.failed) "
                    + "store=\(source.store == nil ? "none" : "connected") pack=\(pack) publicServer=never wall=\(String(format: "%.1f", Date().timeIntervalSince(started)))s")
                if !movementRoads, !ownerRoads, !compute { continue }
            }
            if ownerRoads, !movementRoads {
                let owned = Date()
                let saved = try await library.proposeMissingOwnerRoads(tripID: trips[number].id, pullingFrom: roadStore)
                try await library.confirmIntact()
                print("trip \(number) owner and wider-ground roads: saved=\(saved.count) wall=\(String(format: "%.1f", Date().timeIntervalSince(owned)))s")
                if !compute { continue }
            }
            if movementRoads {
                let started = Date()
                let roads = try await library.computeMovementRoads(tripID: trips[number].id, batch: hopBatch)
                try await library.confirmIntact()
                print("trip \(number) per-movement roads: tasks=\(roads.tasks) attempts=\(roads.attempts) fitting=\(roads.fitting) wall=\(String(format: "%.1f", Date().timeIntervalSince(started)))s")
                // Then the roads of the moves the owner gave a mode, as the app looks for them after.
                let owned = Date()
                let ownerRoads = try await library.proposeMissingOwnerRoads(tripID: trips[number].id, pullingFrom: roadStore)
                print("trip \(number) owner roads: saved=\(ownerRoads.count) wall=\(String(format: "%.1f", Date().timeIntervalSince(owned)))s")
                if !compute { continue }
            }
            if compute {
                // Only the default parameters save roads the app reads; overrides here are for looking, and
                // the roads they save are never drawn.
                try await runCompute(library, trip: trips[number], number: number, parameters: parameters, window: window, json: json)
                continue
            }
            let replay = try await library.replayRouteFirst(tripID: trips[number].id, parameters: parameters,
                pictureDirectory: pictures?.appendingPathComponent("trip-\(number)", isDirectory: true), pictureLimit: pictureLimit,
                pictureJourneys: pictureJourneys, newPictureLimit: newPictures, splitsAtGaps: splits)
            try await library.confirmIntact()
            if json {
                var copy = replay
                if !journeys { copy.journeyLines = []; copy.wrinkleLines = []; copy.splitLines = [] }
                print("trip \(number) " + String(decoding: try encoder.encode(copy), as: UTF8.self))
                continue
            }
            print(summary(replay, number: number))
            if journeys { (replay.journeyLines + replay.wrinkleLines.map { "WRINKLE " + $0 } + replay.splitLines.map { "SPLIT " + $0 }).forEach { print($0) } }
        }
    }

    /// The app's route-first computation on one trip of a library copy, with what the map draws by
    /// road before and after it, and the same computation asked again.
    static func runCompute(_ library: LibrarySession, trip: (id: UUID, days: Int, photos: Int, start: Date, timeZoneID: String), number: Int,
                           parameters: RouteFirstParameters, window: (day: Int, from: Int, to: Int)?, json: Bool) async throws {
        var interval: DateInterval?
        if let window {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: trip.timeZoneID) ?? .gmt
            let day = calendar.date(byAdding: .day, value: window.day - 1, to: calendar.startOfDay(for: trip.start)) ?? trip.start
            interval = DateInterval(start: day.addingTimeInterval(Double(window.from) * 60), end: day.addingTimeInterval(Double(window.to) * 60))
        }
        func km(_ meters: Double) -> String { String(format: "%.1f", meters / 1000) }
        func line(_ label: String, _ m: RouteFirstRoadMeasure) -> String {
            "  \(label): drawn=\(m.drawn) (routeFirst=\(m.drawnRouteFirst) endsOnly=\(m.drawnAnchorsOnly)) road=\(km(m.drawnMeters))km recordedLine=\(km(m.drawnStraightMeters))km "
                + "wrinkled=\(m.wrinkled) (routeFirst=\(m.wrinkledRouteFirst)) routable=\(m.routable) routableWithoutRoad=\(m.routableWithoutRoad) splitSnaps=\(m.splitSnaps)/\(m.sharedPhotos) "
                + "photosMoved=\(m.photosMoved) median=\(Int(m.movedMedianMeters))m max=\(Int(m.movedMaximumMeters))m firmMax=\(Int(m.firmMovedMaximumMeters))m byTime=\(m.photosMovedByTime) byTimeMax=\(Int(m.movedByTimeMaximumMeters))m "
                + "joins=\(m.joins) longJoins=\(m.longJoins) (routeFirst=\(m.longJoinsRouteFirst)) inferredJoinMax=\(Int(m.inferredJoinMaximumMeters))m underRail=\(m.hiddenUnderRail) "
                + "flights=\(m.flights) longUnknown=\(m.longUnknown) airportLegs=\(m.airportLegs) rows=\(m.roadProposalRows) (routeFirst=\(m.routeFirstRows)) read=\(String(format: "%.1f", m.readSeconds))s"
        }
        func windowLines(_ label: String, _ m: RouteFirstRoadMeasure) -> [String] {
            guard let w = m.window else { return [] }
            return ["  window \(label): movements=\(w.movements) pieces=\(w.pieces) (routeFirst=\(w.routeFirstPieces)) road=\(km(w.roadMeters))km "
                + "recordedLineOfDrawn=\(km(w.drawnPhotoOrderMeters))km photoOrder=\(km(w.photoOrderMeters))km wrinkled=\(w.wrinkledPieces) "
                + "joins=\(w.gaps.count) largestGap=\(String(format: "%.1f", w.largestGapMeters))m"] + w.lines.map { "    " + $0 }
        }
        func summaryLine(_ label: String, _ s: RouteFirstRoadSummary?, wall: TimeInterval) -> String {
            guard let s else { return "  \(label): no current analysis" }
            return "  \(label): alreadyCurrent=\(s.alreadyCurrent) abandoned=\(s.abandoned) planned=\(s.plannedJourneys) journeys=\(s.journeys) confident=\(s.confidentJourneys) "
                + "endsOnly=\(s.anchorsOnlyJourneys) movementsInJourneys=\(s.movementsInJourneys) pieces=\(s.pieces) (\(km(s.pieceMeters))km) unrouted=\(s.unrouted) "
                + "rowsWritten=\(s.rowsWritten) photosPlaced=\(s.photosPlaced) byTime=\(s.photosPlacedByTime) matches=\(s.matches) "
                + "match=\(String(format: "%.1f", s.matchSeconds))s prepare=\(String(format: "%.1f", s.prepareSeconds))s graphs=\(s.preparedGraphs) unreadable=\(s.unreadableAreas.count) aheadFailed=\(s.aheadFailures.count) aheadSkipped=\(s.aheadSkipped) wall=\(String(format: "%.1f", wall))s"
                + s.unreadableAreas.map { "\n    unreadable: \($0)" }.joined() + s.aheadFailures.map { "\n    aheadFailed: \($0)" }.joined()
        }
        let before = try await library.measureRecallRoads(tripID: trip.id, automaticChoice: false, window: interval)
        let filtered = try await library.measureRecallRoads(tripID: trip.id, automaticChoice: true, window: nil)
        var started = Date()
        let first = try await library.computeRouteFirstRoads(tripID: trip.id, parameters: parameters)
        let firstWall = Date().timeIntervalSince(started)
        let after = try await library.measureRecallRoads(tripID: trip.id, automaticChoice: true, earlierRoadFallback: true, window: interval)
        let nothing = try await library.measureRecallRoads(tripID: trip.id, automaticChoice: true, earlierRoadFallback: false, window: nil)
        started = Date()
        let second = try await library.computeRouteFirstRoads(tripID: trip.id, parameters: parameters)
        let secondWall = Date().timeIntervalSince(started)
        let again = try await library.measureRecallRoads(tripID: trip.id, automaticChoice: true, window: nil)
        try await library.confirmIntact()
        if json {
            struct Report: Encodable {
                let trip: Int
                let before, beforeWithoutWrinkles, afterEarlierRoadFallback, afterNoFallback, afterSecondRun: RouteFirstRoadMeasure
                let firstRun, secondRun: RouteFirstRoadSummary?
                let firstWallSeconds, secondWallSeconds: Double
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            print(String(decoding: try encoder.encode(Report(trip: number, before: before, beforeWithoutWrinkles: filtered, afterEarlierRoadFallback: after,
                afterNoFallback: nothing, afterSecondRun: again, firstRun: first, secondRun: second, firstWallSeconds: firstWall, secondWallSeconds: secondWall)), as: UTF8.self))
            return
        }
        print("trip \(number): days=\(trip.days) photos=\(trip.photos) movements=\(before.movements)")
        print(line("before (roads as chosen until now)", before))
        print(line("before, wrinkled roads not drawn", filtered))
        print(summaryLine("route-first run 1", first, wall: firstWall))
        print(line("after, fallback (b) earlier road unless a wrinkle", after))
        print(line("after, fallback (a) nothing", nothing))
        print(summaryLine("route-first run 2", second, wall: secondWall))
        print(line("after run 2", again))
        (windowLines("before", before) + windowLines("after", after)).forEach { print($0) }
    }

    /// The defaults with the named fields replaced; a number, `true`/`false`, or a comma list of numbers.
    static func parameters(_ overrides: [String: String]) throws -> RouteFirstParameters {
        guard !overrides.isEmpty else { return RouteFirstParameters() }
        guard var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(RouteFirstParameters())) as? [String: Any] else {
            throw JourneyTool.ToolError.usage
        }
        for (name, text) in overrides {
            guard let current = fields[name] else { throw JourneyTool.ToolError.usage }
            if current is [Any] { fields[name] = text.split(separator: ",").compactMap { Double($0) } }
            else if text == "true" || text == "false" { fields[name] = text == "true" }
            else if let number = Double(text) { fields[name] = current is Int && number == number.rounded() ? Int(number) : number }
            else { throw JourneyTool.ToolError.usage }
        }
        return try JSONDecoder().decode(RouteFirstParameters.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    static func summary(_ replay: RouteFirstReplay, number: Int) -> String {
        let b = replay.baseline, r = replay.routeFirst
        func km(_ meters: Double) -> String { String(format: "%.1f", meters / 1000) }
        func ratio(_ a: Double, _ b: Double) -> String { b > 0 ? String(format: "%.2f", a / b) : "-" }
        func counts(_ values: [String: Int]) -> String { values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ") }
        return """
        trip \(number): days=\(replay.days) photos=\(replay.photos) positions=\(replay.positions) movements=\(replay.movements) visits=\(replay.visits)
          baseline: drawn=\(b.drawnMovements) road=\(km(b.drawnRoadMeters))km straight=\(km(b.drawnStraightMeters))km ratio=\(ratio(b.drawnRoadMeters, b.drawnStraightMeters)) drawnWrinkles=\(b.drawnWrinkles) firstOptions=\(b.firstOptions) firstOptionWrinkles=\(b.firstOptionWrinkles) splitSnaps=\(b.splitSnaps)/\(b.sharedPhotos)
          routeFirst: planned=\(r.plannedJourneys) split=\(r.splitJourneys) legSplit=\(r.legSplitJourneys) trimmed=\(r.trimmedJourneys) journeys=\(r.journeys) confident=\(r.confidentJourneys) noNetwork=\(r.noNetworkJourneys) failures[\(counts(r.failures))] modes[\(counts(r.modes))]
            journeyRoad=\(km(r.journeyRoadMeters))km photoOrder=\(km(r.journeyPhotoOrderMeters))km ratio=\(ratio(r.journeyRoadMeters, r.journeyPhotoOrderMeters)) journeyWrinkles=\(r.journeyWrinkles) endsOnly=\(r.anchorsOnlyJourneys) (\(km(r.anchorsOnlyMeters))km, \(r.anchorsOnlyOver5km) over 5km) longBareStretches=\(r.longUnsupportedStretches) (\(km(r.longUnsupportedMeters))km)
            pieces=\(r.coveredMovements) road=\(km(r.pieceRoadMeters))km straight=\(km(r.pieceStraightMeters))km ratio=\(ratio(r.pieceRoadMeters, r.pieceStraightMeters)) pieceWrinkles=\(r.pieceWrinkles) (long=\(r.pieceLongWrinkles) cannotBeTravelled=\(r.pieceInfeasible) longWithStaleFix=\(r.pieceLongWithStaleFix)) noPieceInConfident=\(r.confidentWithoutPiece) splitSnaps=\(r.splitSnaps)/\(r.sharedPhotos) sharedStarts=\(r.sharedStarts) sharedEnds=\(r.sharedEnds) via=\(r.viaPoints)
            firm placed=\(r.placedFirm) unplaced=\(r.unplacedFirm) movedMedian=\(Int(r.firmMovedMedianMeters))m movedMax=\(Int(r.firmMovedMaximumMeters))m; anchors movedMedian=\(Int(r.anchorMovedMedianMeters))m movedMax=\(Int(r.anchorMovedMaximumMeters))m over50m=\(r.anchorGapsOver50) over100m=\(r.anchorsMovedOver100); weak placed=\(r.placedWeak) unplaced=\(r.unplacedWeak) movedMedian=\(Int(r.weakMovedMedianMeters))m movedMax=\(Int(r.weakMovedMaximumMeters))m over1km=\(r.weakMovedOver1000)
            weak[\(counts(r.weakByRule))] stays=\(r.verifiedStays) rejected[\(counts(r.rejectedStays))] stationary=\(r.stationaryStretches) uncrossed=\(r.uncrossedSteps)
            time: match=\(String(format: "%.1f", r.matchSeconds))s (\(r.matches) matches) prepare=\(String(format: "%.1f", r.prepareSeconds))s (\(r.preparedGraphs) graphs) wall=\(String(format: "%.1f", r.wallSeconds))s
          common movements=\(replay.commonMovements) baseline=\(km(replay.commonBaselineMeters))km routeFirst=\(km(replay.commonRouteFirstMeters))km wrinkles baseline=\(replay.commonBaselineWrinkles) routeFirst=\(replay.commonRouteFirstWrinkles) removedDetours=\(replay.removedDetours.count)
          onlyBaseline=\(replay.onlyBaseline) (noConfidentJourney=\(replay.onlyBaselineNoConfident) inConfidentJourney=\(replay.onlyBaselineInConfident) outsideAJourney=\(replay.onlyBaselineOutside))
          onlyRouteFirst=\(replay.onlyRouteFirst) \(km(replay.onlyRouteFirstMeters))km (baselineNeverAttempted=\(replay.onlyRouteFirstNeverAttempted) unknownIntervalKind=\(replay.onlyRouteFirstGapKind) endsOnly=\(replay.onlyRouteFirstAnchorsOnly) \(km(replay.onlyRouteFirstAnchorsOnlyMeters))km)
        """
    }
}
