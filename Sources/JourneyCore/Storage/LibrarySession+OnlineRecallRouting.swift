import Foundation
#if canImport(os)
import os
#endif

extension LibrarySession {
    /// The street index of each area, as `network(source:)` and `StreetIndex` give it in turn (nil where
    /// the area cannot be read): the bytes are read and checked side by side, and the areas not held
    /// already are parsed and indexed side by side.
    func streetIndexesSideBySide(_ areas: [NetworkDataset]) -> [UUID: RecallWaterHops.StreetIndex?] {
        guard !areas.isEmpty else { return [:] }
        let bytes = rawNetworks(areas)
        let inputs = areas.map { area -> (area: NetworkDataset, held: RoadNetwork?, data: Data?) in
            let key = RetainedRoadNetworkKey(area)
            let data = bytes[key] ?? nil
            guard data != nil else { return (area, nil, nil) }
            let held = networkCache.flatMap { $0.key == key ? $0.graph : nil } ?? roadGraphs.graph(key) ?? joinedRoadAreas.held(area)
            return (area, held, data)
        }
        // One area alone builds its grid on every core.
        let inner = inputs.count == 1 ? RoutingTuning.workers : 1
        let built = (try? ParallelWork.orderedMap(inputs, observesTask: false) { input -> RecallWaterHops.StreetIndex? in
            guard let data = input.data else { return nil }
            guard let graph = input.held ?? (try? OSMNetworkParser.parse(data, includeTransportWays: RetainedRoadNetworkKey(input.area).includesTransportWays))
            else { return nil }
            return RecallWaterHops.StreetIndex(graph, width: inner)
        }) ?? inputs.map { _ in nil }
        var result: [UUID: RecallWaterHops.StreetIndex?] = [:]
        for (input, index) in zip(inputs, built) { result[input.area.id] = .some(index) }
        return result
    }

    /// The open trip's hops as the itinerary and the maps read them: a local, read-only preparation.
    /// Nothing in it is sent anywhere; a walk, drive or ride is drawn only by a road saved on this Mac.
    public func prepareOnlineRecallRoadRouting(tripID: UUID) throws -> RecallOnlineRoadPlan {
        // A preparation replaced while it waited for the library does not read the trip at all.
        try Task.checkCancellation()
        try database.execute("BEGIN DEFERRED")
        do {
            var trace = SnapshotStepTrace("roadplan")
            let workspace = try tripWorkspace(tripID: tripID)
            trace.step("workspace")
            try Task.checkCancellation()
            guard let analysis = workspace.analysis else { throw LibraryError.temporal(String(localized: "먼저 이동 구간을 분석하세요.")) }
            // What the trip already knows about each move: an inferred train ride, and what the photos at
            // either end show (read once by the local model). They set the mode a hop opens with.
            // On a trip the owner says had no train, only a train the owner saved for a hop is one.
            let unused = workspace.unusedModes
            let trains = Set(try recallRailLines(tripID: tripID).filter { $0.analysisID == analysis.id }.map(\.movementID))
            trace.step("rail lines")
            let scenes = try photoScenes(ids: Set(workspace.photos.map(\.id)))
            trace.step("photo scenes \(scenes.count)")
            // In time order, so each movement looks only at the photos near it (a large trip can hold ten thousand or more).
            let timedPhotos = workspace.photos.compactMap { photo in photo.time.map { (photo.id, $0) } }.sorted { $0.1 < $1.1 }
            /// The first photo taken after `time`, or at it when `including`.
            func position(_ time: Date, including: Bool) -> Int {
                var low = 0, high = timedPhotos.count
                while low < high {
                    let middle = (low + high) / 2
                    if including ? timedPhotos[middle].1 < time : timedPhotos[middle].1 <= time { low = middle + 1 } else { high = middle }
                }
                return low
            }
            func scene(near time: Date) -> String? {
                timedPhotos[position(time.addingTimeInterval(-5 * 60), including: true)..<position(time.addingTimeInterval(5 * 60), including: false)]
                    .sorted { (abs($0.1.timeIntervalSince(time)), $0.1) < (abs($1.1.timeIntervalSince(time)), $1.1) }
                    .compactMap { scenes[$0.0] }.first { !$0.isEmpty && $0 != "other" }
            }
            // Photos taken on the way (often without a position of their own) show the vehicle from inside.
            func scenesOnTheWay(between start: Date, and end: Date) -> [String] {
                let first = position(start, including: false), last = max(first, position(end, including: true))
                return timedPhotos[first..<last].compactMap { scenes[$0.0] }.filter { !$0.isEmpty && $0 != "other" }
            }
            // The downloaded all-street areas, read only for a hop whose photos mostly show water: how far its
            // positions lie from every street and path says whether it was on the water. Reading an area
            // takes a while, so the distances are kept for the analysis and these areas and read once.
            // An area holds every street that crosses the box it was asked for, so only there is a position's
            // distance known: the outer parts of long roads it also returns say nothing of the ground beside them.
            // The box is in the area's name, as it was asked for (older areas have no other record of it).
            var streetBoxes: [UUID: OpenStreetMapAreas.Box] = [:]
            let streetAreas = try networkDatasets().filter { area in
                guard area.title.hasPrefix(Self.autoStreetsTitle), let box = OpenStreetMapAreas.Box(fileTitle: area.title) else { return false }
                streetBoxes[area.id] = box
                return true
            }
            let areasKey = FileDigest.sha256(Data(streetAreas.map(\.contentDigest).sorted().joined(separator: "|").utf8))
            trace.step("street areas listed")
            let storedDistances = try heldStreetDistances[tripID] ?? database.entities(Self.streetDistancesKind, tripID: tripID, as: RecallStreetDistances.self).first
            trace.step("street distances read")
            let keptDistances = storedDistances.flatMap { $0.analysisID == analysis.id && $0.areasKey == areasKey ? $0 : nil }
            var streetDistances = keptDistances?.movements ?? [:]
            var streetIndexes: [UUID: RecallWaterHops.StreetIndex?] = [:]
            func streetMeters(_ point: GeoCoordinate) -> Double? {
                var best: Double?
                for area in streetAreas where streetBoxes[area.id].map({ RecallWaterHops.measures(point, in: $0) }) == true {
                    if streetIndexes[area.id] == nil { streetIndexes[area.id] = .some((try? network(source: area)).map { RecallWaterHops.StreetIndex($0, width: routingWorkers) }) }
                    guard let index = streetIndexes[area.id] ?? nil else { continue }
                    let meters = index.meters(from: point)
                    best = min(best ?? meters, meters)
                }
                return best
            }
            // The trip's crossings on the water, judged over all its positions at once: a crossing is
            // cut into many short moves (the pier, the deck, the far pier), and no one of them says much
            // alone. Only legs near a photo of water or of a cabin are measured, which bounds the areas read.
            var crossingsKey: String?, crossings: [DateInterval] = []
            if !unused.contains(.ferry) {
                let legs = try waterLegs(workspace: workspace)
                trace.step("water legs")
                // The ferry areas holding the legs, read only when the crossings are judged again.
                let ferryAreas = try networkDatasets().compactMap { set -> (NetworkDataset, OpenStreetMapAreas.Box)? in
                    guard set.title.hasPrefix(Self.autoFerriesTitle), let box = OpenStreetMapAreas.Box(fileTitle: set.title),
                          legs.contains(where: { box.contains($0.from) || box.contains($0.to) }) else { return nil }
                    return (set, box)
                }
                let key = "rules\(RecallWaterHops.rules):" + areasKey + ":" + ferryAreas.map(\.0.contentDigest).sorted().joined(separator: "|") + ":" + FileDigest.sha256(Data(legs.map {
                    String(format: "%.0f,%.6f,%.6f,%.0f,%.6f,%.6f", $0.start.timeIntervalSince1970, $0.from.latitude, $0.from.longitude,
                           $0.end.timeIntervalSince1970, $0.to.latitude, $0.to.longitude)
                }.joined(separator: ";").utf8))
                crossingsKey = key
                if let kept = storedDistances, kept.crossingsKey == key { crossings = kept.crossings ?? [] }
                else {
                    let ferryLines = ferryAreas.flatMap { area, _ -> [[GeoCoordinate]] in
                        guard let network = try? network(source: area) else { return [] }
                        return network.ways.filter { $0.tags["route"] == "ferry" }.map { $0.nodeIDs.compactMap { network.nodes[$0]?.coordinate } }
                    }
                    // Every area a leg's line lies in is read and indexed side by side first, so the legs
                    // are then judged side by side over indexes that are only read.
                    let points = legs.flatMap(RecallWaterHops.samples)
                    let needed = streetAreas.filter { area in
                        streetIndexes[area.id] == nil && streetBoxes[area.id].map { box in points.contains { RecallWaterHops.measures($0, in: box) } } == true
                    }
                    for (id, index) in streetIndexesSideBySide(needed) { streetIndexes[id] = .some(index) }
                    let held = streetIndexes
                    func heldMeters(_ point: GeoCoordinate) -> Double? {
                        var best: Double?
                        for area in streetAreas where streetBoxes[area.id].map({ RecallWaterHops.measures(point, in: $0) }) == true {
                            guard let index = held[area.id] ?? nil else { continue }
                            let meters = index.meters(from: point)
                            best = min(best ?? meters, meters)
                        }
                        return best
                    }
                    crossings = RecallWaterHops.crossings(legs, streetMeters: heldMeters, ferryLines: ferryLines, width: RoutingTuning.workers)
                }
            }
            trace.step("street areas, crossings")
            // Photos taken at one place: no route between them, and the routes in and out start at its centre.
            let stays = try recallPhotoStays(workspace: workspace)
            trace.step("stays")
            var stayOf: [UUID: Int] = [:]
            for (index, stay) in stays.enumerated() { for id in stay.photoIDs { stayOf[id] = index } }
            let partitions = try activeRecallRoutePartitions(workspace: workspace)
            let pinned = try activeRecallPinnedRoutes(workspace: workspace)
            let reviews = try database.entities("tripReview", as: TripReviewRevision.self)
                .filter { $0.analysisID == analysis.id }
            let latest = Dictionary(reviews.map { ($0.candidateID, $0) }, uniquingKeysWith: { a, b in
                a.createdAt < b.createdAt ? b : a
            })
            // A 기타 move (`RecallOtherMode`) reads `.unknown`: the road plan leaves it out, as it does a saved train.
            let acceptedModes = latest.compactMapValues(RecallOtherMode.acceptedMode)
            var others = Set<UUID>()
            trace.step("partitions, pinned, reviews")
            let selectionPlan = try recallRoadRoutingPlan(workspace: workspace, acceptedModes: acceptedModes,
                aircraftOnGround: try aircraftOnGroundTimes(workspace: workspace))
            trace.step("selection plan")
            let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
            let constraints = try PhotoTrackRouteConstraints(observations: workspace.observations)
            // Positions the road match on this Mac moved off the wrong carriageway (`RoadSideCorrection`),
            // from each move's latest road of this analysis. Directions are asked from the same position,
            // or they would drive to where the carriageways join and back. Never for a photo the owner
            // trusts as recorded. Taken from the trip's proposals of this analysis, which opening the trip
            // has just read (`routingSnapshot`), rather than by looking inside every proposal of the
            // library twice; the moves come out the same (only this analysis's roads count, and an
            // analysis is one trip's). When they cannot be read so, the whole library is looked in as before.
            let moved = try roadPositionAdjustments(analysis: analysis, observations: byID,
                trustedPhotoIDs: trustedRecordedPhotoIDs(tripID: tripID),
                saved: (try? routingSnapshot(tripID: tripID, analysisID: analysis.id))?.proposals)
            trace.step("constraints, moved")
            // A hop the owner saved as a train or a flight stays in the list, so its mode can be changed again.
            // (A flight is left out of the road plan for being too fast to drive, a train for needing rail.)
            let eligible = Set(selectionPlan.tasks.map(\.movementID)).union(selectionPlan.skipped.filter {
                [.nonRoadOnly, .roadTimeConflict].contains($0.reason) && [.rail, .flight, .ferry].contains(acceptedModes[$0.movementID])
            }.map(\.movementID))
            var verified = Set<UUID>(), requests: [RecallOnlineRoadPlan.Request] = [], warnings: [String] = []
            // Moves with a request, moves the owner handles elsewhere (a pinned route, saved stages, a
            // dismissed move), moves whose recorded track is kept as it is, and why each other move was
            // left out. They give the maps and the itinerary their "?" hops.
            var routed = Set<UUID>(), handled = Set<UUID>(), recorded = Set<UUID>(), reasons: [UUID: RecallUnknownHopReason] = [:]
            let forcedIdentity = "\(workspace.revision.id.uuidString)|\(analysis.id.uuidString)|\(analysis.inputSignature)"
            let skips = Dictionary(selectionPlan.skipped.map { ($0.movementID, $0.reason) }, uniquingKeysWith: { first, _ in first })
            /// The first sentence of a longer explanation, for the one line a "?" says.
            func sentence(_ text: String) -> String {
                // An error's text arrives in the app's language: in English its sentences end in ". ".
                guard let end = text.range(of: "다.") ?? (AppLanguage.isEnglish ? text.range(of: ". ") : nil) else { return text }
                return String(text[..<text.index(after: end.lowerBound)])
            }
            // This cache lives only for this SQLite read transaction. The proof for a
            // source includes its reviewed location and map data dependencies.
            let sources = try database.entities("evidenceSource", as: EvidenceSource.self)
            var proofs = [UUID: [String: String]]()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            for movement in analysis.movements.sorted(by: { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }) {
                try Task.checkCancellation()
                let partition = partitions.first { $0.movementID == movement.id }
                let pin = pinned.first { $0.movementID == movement.id }
                if partition != nil || pin != nil || latest[movement.id]?.decision == .dismissed { handled.insert(movement.id) }
                // 기타: the move's two ends joined straight, drawn on this Mac as an inference, never looked up
                // on roads. A recorded track is kept as it is; only the itinerary says the name over it.
                if partition == nil, pin == nil, let review = latest[movement.id], RecallOtherMode.isOther(review) {
                    others.insert(movement.id)
                    let points = movement.pointIDs.compactMap { byID[$0] }
                    if points.contains(where: { $0.origin.isTrackEvidence }) { recorded.insert(movement.id); continue }
                    if let request = RecallOnlineRoadPlan.otherRequest(movementID: movement.id, points: points, identity: forcedIdentity) {
                        requests.append(request); routed.insert(movement.id)
                    } else { handled.insert(movement.id) }
                    continue
                }
                guard eligible.contains(movement.id) || partition != nil || pin != nil else { continue }
                // A pinned route draws its move itself.
                if pin != nil { continue }
                let base = movement.pointIDs.compactMap { byID[$0] }
                guard base.count == movement.pointIDs.count else { continue }
                // Inside one stay (`RecallPhotoStays`): nothing to route, and no "?" either. A mode the
                // owner chose for the move still draws it.
                if partition == nil, latest[movement.id]?.decision != .accepted, let first = base.first, let stay = stayOf[first.id],
                   base.allSatisfy({ stayOf[$0.id] == stay }) {
                    handled.insert(movement.id); continue
                }
                let selection = try constraints.select(photoPoints: base)
                if let reason = selection.unknownReason { warnings.append(reason); reasons[movement.id] = .evidence(sentence(reason)); continue }
                let input: RecallRouteStageInput
                do { input = try RecallRouteStageInput(points: selection.points.sorted { $0.timestamp < $1.timestamp }) }
                catch is CancellationError { throw CancellationError() }
                catch { warnings.append(error.localizedDescription); reasons[movement.id] = .evidence(sentence(error.localizedDescription)); continue }
                try verifyRoutingTrackSupport(input.points.filter { $0.origin.isTrackEvidence } + selection.supportingTrackPoints,
                    verified: &verified)
                var digests: [String: String] = [:]
                for (sourceID, observations) in Dictionary(grouping: input.points + selection.supportingTrackPoints, by: \.sourceID) {
                    if proofs[sourceID] == nil {
                        proofs[sourceID] = try journalObservationProvenance(observations, knownSources: sources).digests
                    }
                    for (key, value) in proofs[sourceID] ?? [:] {
                        guard digests.updateValue(value, forKey: key).map({ $0 == value }) ?? true else {
                            throw JournalError.invalid(String(localized: "경유점의 위치 자료가 서로 일치하지 않습니다."))
                        }
                    }
                }
                let pointIndex = Dictionary(uniqueKeysWithValues: input.points.map { ($0.id, $0) })
                let stages: [(UUID?, TravelMode, [TrackObservation], Bool)]
                if let partition {
                    stages = partition.stages.map { ($0.stage.id, $0.stage.mode,
                        $0.stage.observationIDs.compactMap { pointIndex[$0] }, true) }
                    // Never replace a saved mixed-mode partition with an endpoint shortcut.
                    guard zip(stages, partition.stages).allSatisfy({ $0.0.2.count == $0.1.stage.observationIDs.count }) else {
                        warnings.append(String(localized: "저장한 이동 단계의 경유점이 바뀌었습니다. 단계 구성을 다시 확인하세요.")); continue
                    }
                } else {
                    let review = latest[movement.id]
                    if review?.decision == .dismissed { continue }
                    let human = review?.decision == .accepted && review?.mode != .unknown
                    let mode: TravelMode
                    if human, let reviewedMode = review?.mode { mode = reviewedMode }
                    else {
                        let elapsed = max(1, movement.end.timeIntervalSince(movement.start))
                        let distance = zip(input.points, input.points.dropFirst()).reduce(0.0) {
                            $0 + GeoMath.distance($1.0.coordinate, $1.1.coordinate)
                        }
                        let seen = [scene(near: movement.start), scene(near: movement.end)].compactMap { $0 }
                            + scenesOnTheWay(between: movement.start, and: movement.end)
                        var onWater = false
                        let boatSpeed = distance / elapsed > RecallOnlineRoadPlan.walkingMetersPerSecond
                            && distance / elapsed <= TransportNetworkRouter.maximumMetersPerSecond(.ferry)
                        if boatSpeed, RecallWaterHops.mostlyWater(seen), !workspace.unusedModes(from: movement.start, to: movement.end).contains(.ferry) {
                            // By the positions too: one the owner moves is measured again.
                            let key = movement.id.uuidString + ":" + FileDigest.sha256(Data(input.points.map {
                                String(format: "%.6f,%.6f", $0.coordinate.latitude, $0.coordinate.longitude)
                            }.joined(separator: ";").utf8))
                            var meters = streetDistances[key] ?? []
                            if meters.count != input.points.count {
                                meters = []
                                for point in input.points { meters.append(streetMeters(point.coordinate)) }
                                streetDistances[key] = meters
                            }
                            onWater = RecallWaterHops.onWater(streetMeters: meters, scenes: seen)
                        }
                        mode = RecallOnlineRoadPlan.openingMode(railLine: trains.contains(movement.id),
                            flying: selectionPlan.flying.contains(movement.id), scenes: seen,
                            meters: distance, seconds: elapsed, walkable: movement.modeAlternatives.contains(.walking),
                            gap: movement.kind == .gap, unused: workspace.unusedModes(from: movement.start, to: movement.end), onWater: onWater,
                            crossing: RecallWaterHops.isCrossing(start: movement.start, end: movement.end, in: crossings),
                            inWalk: selectionPlan.walking.contains(movement.id))
                    }
                    stages = [(nil, mode, input.points, human)]
                }
                for (stageID, mode, points, human) in stages {
                    // A train or a flight the owner chose stays in the list, drawn on this Mac.
                    let local = [.rail, .flight, .ferry].contains(mode)
                    guard [.walking, .road, .cycling].contains(mode) || local, (2...129).contains(points.count) else {
                        if points.count > 129 {
                            warnings.append(String(localized: "경유점이 많은 구간은 원시 트랙을 유지합니다."))
                            // A recorded track is drawn as it is; only photos alone leave such a move a "?".
                            if points.contains(where: { $0.origin.isTrackEvidence }) || !selection.supportingTrackPoints.isEmpty {
                                recorded.insert(movement.id)
                            } else if human, partition == nil, let forced = RecallOnlineRoadPlan.forcedRequest(
                                movementID: movement.id, points: points, mode: mode, identity: forcedIdentity) {
                                // The owner chose the mode: the move's two ends are joined with it.
                                requests.append(forced); routed.insert(movement.id)
                            } else { reasons[movement.id] = .tooManyWaypoints }
                        }
                        continue
                    }
                    let encoded = try encoder.encode(points)
                    let proof = digests.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: "|")
                    // Only a hop routed by the app's own choice on roads: stages the owner saved keep their positions.
                    var placed = partition == nil ? (moved[movement.id]?[mode.recallRoadMode ?? .walking] ?? [:]) : [:]
                    // A hop leaving or reaching a stay does so at its centre, not at a stray reading of it.
                    if partition == nil, let first = points.first, let last = points.last {
                        for point in [first, last] where placed[point.id] == nil {
                            if let stay = stayOf[point.id], stays[stay].centre != point.coordinate { placed[point.id] = stays[stay].centre }
                        }
                    }
                    var identity = [workspace.revision.id.uuidString, analysis.id.uuidString, analysis.inputSignature,
                        movement.id.uuidString, partition?.id.uuidString ?? "", stageID?.uuidString ?? "",
                        mode.rawValue, proof, FileDigest.sha256(encoded)].joined(separator: "|")
                    for point in points { if let coordinate = placed[point.id] { identity += "|moved:\(point.id.uuidString):\(coordinate.latitude),\(coordinate.longitude)" } }
                    requests.append(.init(id: FileDigest.sha256(Data(identity.utf8)), movementID: movement.id,
                        stageID: stageID, mode: mode, points: points.map {
                            placed[$0.id].map { [id = $0.id, time = $0.timestamp] in .init(id: id, coordinate: $0, time: time, basis: .inferredRoadPosition) }
                                ?? .init(id: $0.id, coordinate: $0.coordinate, time: $0.timestamp, basis: .sourceObservation)
                        }, exclusions: [], humanSelectedMode: human, start: points[0].timestamp, end: points[points.count - 1].timestamp))
                    routed.insert(movement.id)
                }
            }
            // Every other move that covers ground. A recorded track draws its move (solid); nothing
            // replaces it. A mode the owner saved wins over the rules that left a move out and joins its
            // two ends, where those rules allow it (`acceptsForcedMode`). Without one the move is a "?"
            // hop, with the reason it was left out, unless the map draws it as a flight (long and fast,
            // or cabin samples joined to such a hop), a taxi run next to one, or an inferred train ride.
            var unrouted: [RecallOnlineRoadPlan.Unrouted] = []
            for movement in analysis.movements.sorted(by: { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) })
                where !routed.contains(movement.id) && !handled.contains(movement.id) && !recorded.contains(movement.id) {
                try Task.checkCancellation()
                let points = movement.pointIDs.compactMap { byID[$0] }
                guard !points.contains(where: { $0.origin.isTrackEvidence }), let ends = RecallOnlineRoadPlan.forcedEndpoints(points) else { continue }
                // As for the moves routed above: none inside one stay unless the owner chose its mode, and
                // a "?" leaving or reaching a stay does so at its centre, where the map stands its photos.
                if latest[movement.id]?.decision != .accepted, let first = points.first, let stay = stayOf[first.id],
                   points.count == movement.pointIDs.count, points.allSatisfy({ stayOf[$0.id] == stay }) { continue }
                let from = stayOf[ends.first.id].map { stays[$0].centre } ?? ends.first.coordinate
                let to = stayOf[ends.last.id].map { stays[$0].centre } ?? ends.last.coordinate
                let meters = GeoMath.distance(ends.first.coordinate, ends.last.coordinate)
                let skip = skips[movement.id]
                guard meters > 100, skip != .nearby else { continue }
                let accepts = reasons[movement.id] == nil
                    && RecallOnlineRoadPlan.acceptsForcedMode(points: points, pointCount: movement.pointIDs.count, skip: skip)
                if accepts, let mode = acceptedModes[movement.id],
                   let forced = RecallOnlineRoadPlan.forcedRequest(movementID: movement.id, points: points, mode: mode, identity: forcedIdentity) {
                    requests.append(forced); continue
                }
                guard !selectionPlan.taxiing.contains(movement.id), !trains.contains(movement.id),
                      !selectionPlan.flying.contains(movement.id), from != to else { continue }
                let seconds = ends.last.timestamp.timeIntervalSince(ends.first.timestamp)
                let reason = reasons[movement.id] ?? .skipped(skip ?? .insufficientEvidence, seconds: seconds, meters: meters)
                unrouted.append(.init(movementID: movement.id, start: ends.first.timestamp, end: ends.last.timestamp,
                    from: from, to: to, reason: reason, acceptsMode: accepts))
            }
            let fingerprint = FileDigest.sha256(Data((analysis.inputSignature + requests.map(\.id).joined()).utf8))
            trace.step("requests")
            let result = RecallOnlineRoadPlan(tripID: tripID, tripRevisionID: workspace.revision.id,
                analysisID: analysis.id, fingerprint: fingerprint, requests: requests, warnings: Array(Set(warnings)).sorted(),
                unrouted: unrouted, flying: selectionPlan.flying.union(selectionPlan.taxiing).subtracting(others))
            try Task.checkCancellation()
            try database.execute("COMMIT")
            // The street distances are kept for the next time the trip opens, in place of older ones, which
            // would otherwise keep naming an analysis compaction may remove.
            let current = RecallStreetDistances(tripID: tripID, analysisID: analysis.id, areasKey: areasKey, movements: streetDistances,
                crossingsKey: crossingsKey, crossings: crossings)
            if storedDistances.map({ $0 != current }) ?? (!streetDistances.isEmpty || crossingsKey != nil) { keepStreetDistances(current) }
            return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    static let streetDistancesKind = "recallStreetDistances"

    /// One record per trip, under an id made from the trip's; none when no hop was measured. Only a
    /// shortcut for the next opening: a full disk, a busy or read-only library never keeps the plan back.
    /// While the check behind opening runs a write would hold the session, and the trip being opened with it, until
    /// the check ends (a minute for a large library): the record is held here meanwhile (`keepHeldStreetDistances`).
    func keepStreetDistances(_ record: RecallStreetDistances) {
        if database.checksBehind { heldStreetDistances[record.tripID] = record; return }
        do {
            let id = try PhotoEvidenceIdentifier.make("journey-street-distances-v1:\(record.tripID.uuidString)")
            try database.execute("BEGIN IMMEDIATE")
            do {
                try database.execute("DELETE FROM entities WHERE id=? AND kind=?", [.text(id.uuidString), .text(Self.streetDistancesKind)])
                if !record.movements.isEmpty || record.crossingsKey != nil { try database.insert(record, id: id, kind: Self.streetDistancesKind) }
                try database.execute("COMMIT")
            } catch { try? database.execute("ROLLBACK"); throw error }
        } catch {
            Logger(subsystem: AppIdentity.logSubsystem, category: "library")
                .error("Street distances not kept: \(String(describing: error), privacy: .public)")
        }
    }

    /// Saves the street distances measured while the check behind opening ran, once it found the library intact.
    public func keepHeldStreetDistances() {
        guard (try? database.confirmIntact()) != nil, !database.isInTransaction else { return }
        let held = heldStreetDistances
        heldStreetDistances = [:]
        for record in held.values { keepStreetDistances(record) }
    }
}

/// How far each position of a trip's hops lies from every street and path of the downloaded all-street
/// areas (`RecallWaterHops`), for one analysis and one set of areas. Only hops whose photos mostly show
/// water are measured. Derived and replaceable: a new analysis or new areas measure again.
struct RecallStreetDistances: Codable, Equatable {
    let tripID: UUID
    let analysisID: UUID
    let areasKey: String
    /// By movement and its positions, a distance for each position in order; nil where no area measures it.
    let movements: [String: [Double?]]
    /// The trip's crossings on the water (`RecallWaterHops.crossings`) and what they were judged from:
    /// the areas and the legs measured. Absent in records kept before crossings were judged.
    var crossingsKey: String? = nil
    var crossings: [DateInterval]? = nil
}

extension RecallOnlineRoadPlan.Request {
    /// The hop this request draws, whatever its mode or the saved revision behind it: the movement,
    /// and for a saved stage the observation it starts from (stage IDs are new on every save).
    public var hopKey: String {
        "\(movementID.uuidString):\(stageID == nil ? "" : points.first?.id.uuidString ?? "")"
    }
}

extension RecallOnlineRoadPlan {
    /// Values kept per request of `previous` (an unsaved preview, say), moved to the requests of this
    /// plan that draw the same hop. Hops that no longer exist are dropped.
    public func carrying<Value>(_ values: [String: Value], from previous: RecallOnlineRoadPlan) -> [String: Value] {
        let old = Dictionary(previous.requests.map { ($0.id, $0.hopKey) }, uniquingKeysWith: { first, _ in first })
        let current = Dictionary(requests.map { ($0.hopKey, $0.id) }, uniquingKeysWith: { first, _ in first })
        var result: [String: Value] = [:]
        for (id, value) in values { if let key = old[id], let next = current[key] { result[next] = value } }
        return result
    }
}
