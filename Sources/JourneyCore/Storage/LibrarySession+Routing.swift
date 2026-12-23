import Foundation
import Crypto

extension LibrarySession {
    /// The retained road datasets. An automatic area whose bytes are no longer kept anywhere (the road
    /// cache was removed, or the database was copied without it) is not one: the next 동선 계산 fetches it again.
    public func networkDatasets() throws -> [NetworkDataset] { try keptNetworkDatasets() }
    func readNetworkDatasets() throws -> [NetworkDataset] {
        let all = try database.entities("networkDataset", as: NetworkDataset.self)
        let automatic = all.filter { $0.title.hasPrefix(Self.automaticNetworkPrefix) }
        guard !automatic.isEmpty else { return all }
        let kept = try database.libraryNetworkIDs().union(database.cachedNetworkIDs())
        let missing = Set(automatic.map(\.id.uuidString)).subtracting(kept)
        return missing.isEmpty ? all : all.filter { !missing.contains($0.id.uuidString) }
    }
    public func routingSnapshot() throws -> RoutingSnapshot {
        try RoutingSnapshot(datasets: database.entities("networkDataset", as: NetworkDataset.self), proposals: database.entities("roadProposal", as: RoadRouteProposal.self), reviews: database.entities("roadReview", as: RoadRouteReview.self))
    }

    /// What opening one trip needs: its proposals of the given analysis and every proposal of this trip a
    /// review names. Rows of other trips or superseded analyses are not decoded, so a malformed one cannot
    /// block the open, even when another trip's review names it. A named row whose trip cannot be read still fails.
    func routingSnapshot(tripID: UUID, analysisID: UUID?) throws -> RoutingSnapshot {
        if RoutingTuning.keepsReads { return try keptRoutingSnapshot(tripID: tripID, analysisID: analysisID) }
        // Inside a read transaction the answer is kept for that unchanged library state, so opening
        // the same trip again (without an edit in between) does not decode its proposals again.
        let stamp = try? database.readSnapshot()
        if let stamp, let cached = tripRoutingCache, cached.stamp == stamp, cached.tripID == tripID, cached.analysisID == analysisID {
            return cached.snapshot
        }
        tripRoutingCache = nil
        let snapshot = try readRoutingSnapshot(tripID: tripID, analysisID: analysisID)
        if let stamp { tripRoutingCache = (stamp, tripID, analysisID, snapshot) }
        return snapshot
    }
    /// Gives a library made before it the index a trip's road proposals are read by
    /// (`Database.roadProposalTripIndex`). Made once, by one look inside every proposal (seconds on a
    /// large library); from then on opening a trip reads only that trip's. Adds an index and changes no record.
    public func addRoadProposalTripIndexIfMissing() throws {
        guard !database.hasRoadProposalTripIndex, !database.isInTransaction else { return }
        try database.execute("BEGIN IMMEDIATE")
        do { try database.execute(Database.roadProposalTripIndex); try database.execute("COMMIT") }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    /// Gives a library with many road areas the index their records are read together by (`Database.networkDatasetIndex`). Made
    /// once. The records are read first, a few at a time beside the session's own work, so that the index is then made from
    /// memory: a slow drive holds up neither the screen nor a save meanwhile. Adds an index and changes no record.
    public func addNetworkDatasetIndexIfMissing(fewest: Int = 256) async throws {
        guard !database.hasNetworkDatasetIndex, !database.isInTransaction else { return }
        let rowIDs = try database.networkDatasetRowIDs()
        guard rowIDs.count >= fewest else { return }
        let url = database.fileURL
        for start in stride(from: 0, to: rowIDs.count, by: 64) {
            try Task.checkCancellation()
            // Rows that cannot be read now (another connection is writing) are read when the index is made.
            await Task.detached(priority: .utility) { try? Database.readAheadRecords(at: url, rowIDs: rowIDs[start..<min(start + 64, rowIDs.count)]) }.value
        }
        try Task.checkCancellation()
        guard !database.isInTransaction else { return }
        try database.execute("BEGIN IMMEDIATE")
        do { try database.execute(Database.networkDatasetIndex); try database.execute("COMMIT") }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
    /// Lets go of what is kept to reopen a trip quickly: its decoded road proposals (with their road
    /// geometry) and its preview workspace. The app calls it when the trip screen closes and on a
    /// memory warning; the next open reads them again.
    public func releaseOpenTripCaches() {
        tripRoutingCache = nil; previewWorkspaceCache = nil; forgetRoutingReads()
        roadGraphs.clear(); parsesRoadsAhead = false
        joinedRoadAreas = RouteFirstNetworks.joinedAreas(); joinedRoadCache = []; unjoinableAreas = []
    }
    /// The trip's routing snapshot kept for the library state it was read in. Only road proposals are
    /// added to the library while that state holds (every other change reads it afresh), so the rows the
    /// query would add since are the rows saved after the last one it read: those are read and added.
    /// It is made of road datasets, proposals and reviews alone, so a photo's scene or other reading
    /// written meanwhile leaves it standing.
    private func keptRoutingSnapshot(tripID: UUID, analysisID: UUID?) throws -> RoutingSnapshot {
        let stamp = try database.cacheStamp(ignoringReadings: true)
        guard let kept = routingMemo.tripRouting, kept.stamp == stamp, kept.tripID == tripID, kept.analysisID == analysisID else {
            routingMemo.tripRouting = nil
            routingMemo.reads[\RoutingMemo.tripRouting, default: 0] += 1
            let last = try database.lastRoadProposalRowID()
            let snapshot = try readRoutingSnapshot(tripID: tripID, analysisID: analysisID)
            if try database.cacheStamp(ignoringReadings: true) == stamp { routingMemo.tripRouting = .init(stamp: stamp, tripID: tripID, analysisID: analysisID, lastRowID: last, snapshot: snapshot) }
            return snapshot
        }
        let last = try database.lastRoadProposalRowID()
        var snapshot = kept.snapshot
        if last > kept.lastRowID {
            let added = try readRoutingSnapshot(tripID: tripID, analysisID: analysisID, reviews: kept.snapshot.reviews, after: kept.lastRowID, upTo: last)
            snapshot = RoutingSnapshot(datasets: kept.snapshot.datasets, proposals: kept.snapshot.proposals + added, reviews: kept.snapshot.reviews)
        }
        if RoutingTuning.verifies {
            let fresh = try readRoutingSnapshot(tripID: tripID, analysisID: analysisID)
            precondition(fresh.proposals == snapshot.proposals && fresh.datasets == snapshot.datasets && fresh.reviews == snapshot.reviews,
                "A kept trip routing snapshot differs from the library")
        }
        if try database.cacheStamp(ignoringReadings: true) == stamp { routingMemo.tripRouting = .init(stamp: stamp, tripID: tripID, analysisID: analysisID, lastRowID: last, snapshot: snapshot) }
        return snapshot
    }

    private func readRoutingSnapshot(tripID: UUID, analysisID: UUID?) throws -> RoutingSnapshot {
        var trace = SnapshotStepTrace("routing")
        let reviews = try database.entities("roadReview", as: RoadRouteReview.self)
        trace.step("reviews \(reviews.count)")
        let datasets = try database.entities("networkDataset", as: NetworkDataset.self)
        trace.step("datasets \(datasets.count)")
        let rows = try roadProposalRows(tripID: tripID, analysisID: analysisID, reviews: reviews, after: nil, upTo: nil)
        trace.step("proposal rows \(rows.count), \(rows.reduce(0) { $0 + $1.count } / 1024) KB")
        let proposals = try database.decodeAll(rows, as: RoadRouteProposal.self)
        trace.step("proposals decoded")
        return RoutingSnapshot(datasets: datasets, proposals: proposals, reviews: reviews)
    }

    /// The proposals of the trip snapshot's query, those saved after row `after` (up to row `upTo`) when given.
    private func readRoutingSnapshot(tripID: UUID, analysisID: UUID?, reviews: [RoadRouteReview], after: Int64?, upTo: Int64?) throws -> [RoadRouteProposal] {
        try database.decodeAll(roadProposalRows(tripID: tripID, analysisID: analysisID, reviews: reviews, after: after, upTo: upTo), as: RoadRouteProposal.self)
    }

    /// The rows of the trip snapshot's query: those of the trip and the analysis (any analysis when nil) and
    /// those the reviews name, in the order they were saved; only those saved after row `after` (up to row
    /// `upTo`) when given. `usingIndex: false` looks inside every proposal of the library, as a library
    /// without the trip index (`Database.roadProposalTripIndex`) is read.
    func roadProposalRows(tripID: UUID, analysisID: UUID?, reviews: [RoadRouteReview], after: Int64?, upTo: Int64?,
                          usingIndex: Bool = true) throws -> [Data] {
        let named = String(decoding: try JSONEncoder().encode(Set(reviews.map(\.proposalID.uuidString))), as: UTF8.self)
        let analysis = analysisID?.uuidString ?? ""
        let range = after.map { " AND rowid > \($0)" + (upTo.map { " AND rowid <= \($0)" } ?? "") } ?? ""
        let passes = """
            CASE WHEN json_valid(CAST(payload AS TEXT)) THEN
                coalesce(json_extract(CAST(payload AS TEXT),'$.tripID') = ?2 AND
                    (id IN (SELECT value FROM json_each(?1)) OR ?3 = '' OR json_extract(CAST(payload AS TEXT),'$.analysisID') = ?3),
                    id IN (SELECT value FROM json_each(?1)))
            ELSE id IN (SELECT value FROM json_each(?1)) END
            """
        func query(_ slice: String) -> String { "SELECT payload FROM entities WHERE kind='roadProposal'\(range)\(slice) AND \(passes) ORDER BY rowid" }
        let values: [Database.Value] = [.text(named), .text(tripID.uuidString), .text(analysis)]
        if usingIndex, database.hasRoadProposalTripIndex {
            // A row the test passes is either the trip's of the analysis (any analysis when none is named),
            // found by the index, or one a review names, found by its id: only those are looked inside.
            let ofAnalysis = analysisID == nil ? "" : " AND \(Database.analysisOfProposal)=?3"
            let rows = try database.rows("""
                SELECT payload FROM entities WHERE rowid IN (
                    SELECT rowid FROM entities INDEXED BY entities_road_proposal_trip
                        WHERE kind='roadProposal' AND \(Database.tripOfProposal)=?2\(ofAnalysis)
                    UNION
                    SELECT rowid FROM entities WHERE id IN (SELECT value FROM json_each(?1)) AND +kind='roadProposal')\(range)
                AND +kind='roadProposal' AND \(passes) ORDER BY rowid
                """, values)
            if RoutingTuning.verifies {
                let plain = try database.rows(query(""), values)
                precondition(rows == plain, "road proposals read by the trip index differ")
            }
            return rows
        }
        // Every proposal of the library is looked inside: read side by side when it is the whole of them.
        let rows = after == nil ? try database.rowsSideBySide(kind: "roadProposal", query, values) : try database.rows(query(""), values)
        if RoutingTuning.verifies, after == nil {
            let plain = try database.rows(query(""), values)
            precondition(rows == plain, "road proposals read side by side differ")
        }
        return rows
    }

    /// Where the road matches of an analysis moved recorded positions onto a neighbouring way
    /// (`RoadSideCorrection`), by move, road mode and observation. Only from the road asking for that
    /// move and mode again would give: the newest whole road of this analysis saved as the current
    /// rule saves it, with the photos the owner trusts today (or carried over unchanged from an
    /// earlier analysis), or, while no such road has replaced it, the one an earlier version of the
    /// rule saved. A newer road without moves leaves none; so does a road that moved a photo
    /// the owner has trusted as recorded, or placed, since.
    /// A position recorded elsewhere since is left out. Only the roads of moves that carry a move are decoded.
    ///
    /// These are the moves of the roads matched for a movement alone. A journey's slice carries the
    /// places of its own photos and is not among them: a slice's places hold only while that very slice
    /// is the line drawn (`RouteFirstRoads.places`, applied where the map is put together), never for
    /// another road of the same move and mode, such as one the owner reviewed.
    /// `saved`, when the caller has already read the trip's proposals of this analysis (in the order
    /// they were saved), spares reading and decoding them again.
    func roadPositionAdjustments(analysis: TripAnalysis, observations: [UUID: TrackObservation],
                                 trustedPhotoIDs: Set<UUID>,
                                 saved: [RoadRouteProposal]? = nil) throws -> [UUID: [RoadMode: [UUID: GeoCoordinate]]] {
        let candidates: [RoadRouteProposal]
        if let saved {
            let moved = Set(saved.filter { $0.analysisID == analysis.id && $0.positionAdjustments != nil && !$0.isRouteFirst }.map(\.movementID))
            guard !moved.isEmpty else { return [:] }
            candidates = saved.filter { moved.contains($0.movementID) }
        } else {
            let moved = Set(Database.decodeEachRow(try database.rowsSideBySide(kind: "roadProposal", { slice in """
                SELECT payload FROM entities WHERE kind='roadProposal'\(slice)
                  AND instr(payload, CAST('"positionAdjustments"' AS BLOB)) > 0 ORDER BY rowid
                """ }, []), as: RoadRouteProposal.self).compactMap { proposal -> String? in
                guard let proposal, proposal.analysisID == analysis.id,
                      proposal.positionAdjustments != nil, !proposal.isRouteFirst else { return nil }
                return proposal.movementID.uuidString
            }.compactMap { $0 })
            guard !moved.isEmpty else { return [:] }
            let rows = try database.rowsSideBySide(kind: "roadProposal", { slice in """
                SELECT payload FROM entities WHERE kind='roadProposal'\(slice) AND
                    CASE WHEN json_valid(CAST(payload AS TEXT)) THEN
                        coalesce(json_extract(CAST(payload AS TEXT),'$.movementID') IN (SELECT value FROM json_each(?)), 0)
                    ELSE 0 END
                ORDER BY rowid
                """ }, [.text(String(decoding: try JSONEncoder().encode(moved.sorted()), as: UTF8.self))])
            candidates = Database.decodeEachRow(rows, as: RoadRouteProposal.self).compactMap { $0 }
        }
        struct Hop: Hashable { let movementID: UUID; let mode: RoadMode }
        // Whether each road counts, worked out side by side (each on its own); the error of the first
        // road in order that cannot be signed is thrown, as the loop in turn throws it.
        let counts = try ParallelWork.orderedMap(candidates, observesTask: false) { proposal -> Bool in
            guard proposal.analysisID == analysis.id, !proposal.isRouteFirst,
                  proposal.analysisSignature == analysis.inputSignature, proposal.hasCurrentTiming, !proposal.isPartial else { return false }
            if proposal.carriedFromProposalID == nil {
                let signatures = try Self.roadRequestSignatures(analysisID: proposal.analysisID, movementID: proposal.movementID,
                    datasetDigest: proposal.ownerRequestDigest ?? proposal.datasetDigest, mode: proposal.mode, radius: proposal.maximumSnapDistance,
                    points: proposal.points, supportPointIDs: proposal.supportingTrackPoints?.map(\.id), trustedPhotoIDs: trustedPhotoIDs)
                // A road an earlier version of the rule saved counts too. Nothing matches roads again
                // when a trip is opened, so until the next 동선 계산 replaces it, it is the hop's road, and
                // leaving its moves out would ask directions from the wrong way again.
                guard ([signatures.current, signatures.untrusted] + signatures.priorSide).contains(where: { own in
                    own.map { proposal.requestSignature == $0 || proposal.requestSignature == $0 + RoadRequestSignatures.walkway } ?? false
                }) else { return false }
            }
            return true
        }
        var newest: [Hop: RoadRouteProposal] = [:]
        // An owner row that drew no road and moved no photo leaves the hop to the road the map still draws for it.
        for (proposal, counted) in zip(candidates, counts) where counted && !(proposal.ownerRequestDigest != nil
            && proposal.options.isEmpty && (proposal.positionAdjustments ?? []).isEmpty) {
            newest[Hop(movementID: proposal.movementID, mode: proposal.mode)] = proposal
        }
        var result: [UUID: [RoadMode: [UUID: GeoCoordinate]]] = [:]
        for (hop, proposal) in newest {
            guard let adjustments = proposal.positionAdjustments,
                  adjustments.allSatisfy({ move in
                      observations[move.observationID].map { RoadSideCorrection.isMovable($0, trustedPhotoIDs: trustedPhotoIDs) } ?? true
                  }) else { continue }
            result[hop.movementID, default: [:]][hop.mode] = Dictionary(adjustments.filter {
                observations[$0.observationID]?.coordinate == $0.recorded
            }.map { ($0.observationID, $0.placed) }, uniquingKeysWith: { first, _ in first })
        }
        return result
    }

    /// The signatures a road request is saved under: by the current rules, and by each earlier set
    /// of rules a saved road may still carry.
    struct RoadRequestSignatures {
        /// By the current rules, with the positions of the request the owner trusts as recorded.
        let current: String
        /// By the current rules as if none were trusted; nil when none is.
        let untrusted: String?
        /// From before positions could be moved off the wrong way, and by each earlier version of
        /// that rule (`RoadSideCorrection`).
        let priorSide: [String]
        let priorEndpoint: String, previousTimeBudget: String, previousRepeat: String, previousTimed: String, previous: String
        /// What follows the signature of a walk compared with the walkways.
        static let walkway = ":" + PedestrianRoadProfile.version
    }

    /// A request is the analysis, the move, the network, the mode, the snap distance and the
    /// positions: `points` in time order, `supportPointIDs` when a recorded track bounds them. The
    /// positions the owner trusts as recorded are part of it, as no match may move them: trusting a
    /// photo, or going back on it, asks for another road.
    static func roadRequestSignatures(analysisID: UUID, movementID: UUID, datasetDigest: String, mode: RoadMode, radius: Double,
        points: [TrackObservation], supportPointIDs: [UUID]?, trustedPhotoIDs: Set<UUID>) throws -> RoadRequestSignatures {
        struct Request: Encodable {
            var version: String
            let analysisID: UUID; let movementID: UUID; let datasetDigest: String; let mode: RoadMode; let radius: Double; let pointIDs: [UUID]
            let supportPointIDs: [UUID]?
            var trustedPointIDs: [UUID]? = nil
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        func digest(_ request: Request) throws -> String {
            SHA256.hash(data: try encoder.encode(request)).map { String(format: "%02x", $0) }.joined()
        }
        var request = Request(version: supportPointIDs != nil ? "photo-track-network-v3-permit" : "spherical-edge-layered-network-v4-permit",
            analysisID: analysisID, movementID: movementID, datasetDigest: datasetDigest, mode: mode, radius: radius,
            pointIDs: points.map(\.id), supportPointIDs: supportPointIDs)
        if points.contains(where: TripAnalyzer.isUncertainPhotoCorrection) { request.version += "-uncertain-end-v1" }
        let previous = try digest(request)
        request.version += "-timed-alternatives"
        let previousTimed = try digest(request)
        request.version += "-repeat-aware"
        let previousRepeat = try digest(request)
        request.version += "-time-budget"
        let previousTimeBudget = try digest(request)
        request.version += "-waypoint-guided"
        if mode == .driving { request.version += "-\(DrivingTimingProfile.version)" }
        let priorEndpoint = try digest(request)
        if mode == .driving, points.count == 2 { request.version += "-endpoint-retry-v1" }
        // Roads saved before positions could be moved off the wrong way, when only a car's or a
        // bicycle's could, or by an earlier version of the rule for every means of travel.
        var priorSide = [try digest(request)]
        for earlier in (mode == .walking ? [] : [RoadSideCorrection.earlierRoadVersion]) + RoadSideCorrection.earlierTravelVersions {
            var saved = request
            saved.version += "-\(earlier)"
            priorSide.append(try digest(saved))
        }
        request.version += "-\(RoadSideCorrection.version)"
        // A long hop is matched over the areas across it joined (`RecallRegionalRoadSources.joined`), also
        // where one area alone holds it: a road saved before for it is matched again.
        if RecallRegionalRoadSources.isLong(points.map(\.coordinate)) { request.version += "-\(RecallRegionalRoadSources.joinedVersion)" }
        let untrusted = try digest(request)
        let trusted = points.filter { $0.recallPhotoID.map(trustedPhotoIDs.contains) == true }.map(\.id)
        guard !trusted.isEmpty else {
            return RoadRequestSignatures(current: untrusted, untrusted: nil, priorSide: priorSide, priorEndpoint: priorEndpoint,
                previousTimeBudget: previousTimeBudget, previousRepeat: previousRepeat, previousTimed: previousTimed, previous: previous)
        }
        request.trustedPointIDs = trusted
        return RoadRequestSignatures(current: try digest(request), untrusted: untrusted, priorSide: priorSide, priorEndpoint: priorEndpoint,
            previousTimeBudget: previousTimeBudget, previousRepeat: previousRepeat, previousTimed: previousTimed, previous: previous)
    }

    /// The photos whose recorded position the owner trusts as it is: no match moves them.
    func trustedRecordedPhotoIDs(tripID: UUID) throws -> Set<UUID> {
        try remembered(\.trusted, key: tripID, ignoringReadings: true, same: ==) {
            Set(try photoPlacementChoices(tripID: tripID).filter { $0.value == .recorded }.keys)
        }
    }

    /// Keep the access summary of an area a road was just saved from, so the next open draws it without
    /// reading the area again.
    func rememberRoadAccess(source: NetworkDataset, graph: RoadNetwork) {
        let key = RetainedRoadNetworkKey(source)
        guard let directory = roadAccessDirectory, RoadAccessDiskCache.read(key, in: directory) == nil else { return }
        RoadAccessDiskCache.write(RoadAccessSummary(graph), for: key, in: directory)
    }

    /// Stage review signatures only consume proposals with a review.
    func reviewedRoadRoutingSnapshot() throws -> RoutingSnapshot {
        let datasets = try networkDatasets()
        let reviews = try database.entities("roadReview", as: RoadRouteReview.self)
        let ids = Set(reviews.map { $0.proposalID.uuidString })
        guard !ids.isEmpty else { return RoutingSnapshot(datasets: datasets, proposals: [], reviews: reviews) }
        let encodedIDs = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        let rows = try database.rows("""
            SELECT payload FROM entities WHERE kind='roadProposal'
              AND id IN (SELECT value FROM json_each(?))
            ORDER BY rowid
            """, [.text(encodedIDs)])
        return try RoutingSnapshot(datasets: datasets, proposals: database.decodeAll(rows, as: RoadRouteProposal.self), reviews: reviews)
    }

    @discardableResult public func importNetwork(at file: URL, origin: NetworkDataset.Origin, attribution: String = "", licenseURL: String? = nil,
        includeTransportWays: Bool = false, expectedDigest: String? = nil) throws -> NetworkDataset {
        try importNetwork(at: file, origin: origin, attribution: attribution, licenseURL: licenseURL,
            includeTransportWays: includeTransportWays, expectedDigest: expectedDigest, parsed: nil)
    }

    /// `parsed`: the file's bytes already parsed with `includeTransportWays` (`OSMNetworkParser.parse`),
    /// which is what parsing them here gives.
    func importNetwork(at file: URL, origin: NetworkDataset.Origin, attribution: String = "", licenseURL: String? = nil,
        includeTransportWays: Bool = false, expectedDigest: String? = nil, parsed: RoadNetwork?) throws -> NetworkDataset {
        let access = ScopedAccess(file)
        defer { withExtendedLifetime(access) {} }
        let before = try FileFingerprint.read(file)
        guard before.bytes > 0, before.bytes <= 64 * 1024 * 1024 else { throw LibraryError.temporal(String(localized: "64MiB 이하의 비어 있지 않은 OSM XML 파일을 선택하세요.")) }
        let data = try Data(contentsOf: file)
        let xml = try OSMFileContents.xml(data)
        if NetworkSourceDeclaration.parse(Data(xml.prefix(65_536)))?.format == "GTFS", origin == .openStreetMap {
            throw LibraryError.temporal(String(localized: "이 파일은 GTFS 형상을 변환한 자료입니다. OpenStreetMap 출처로 보관하지 않고 원래 제공자·라이선스를 선택해주세요."))
        }
        guard try FileFingerprint.read(file) == before else { throw LibraryError.temporal(String(localized: "읽는 중에 도로 파일이 바뀌었습니다. 내보내기가 끝난 뒤 다시 선택하세요.")) }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard expectedDigest == nil || expectedDigest == digest else {
            throw LibraryError.temporal(String(localized: "시험한 뒤 도로 파일이 바뀌었습니다. 새 파일을 다시 시험해주세요."))
        }
        if let existing = try networkDatasets().first(where: { $0.contentDigest == digest && ($0.includesTransportWays ?? false) == includeTransportWays }) {
            _ = try rawNetwork(datasetID: existing.id)
            return existing
        }
        let graph = try parsed ?? OSMNetworkParser.parseXML(xml, includeTransportWays: includeTransportWays)
        guard try FileFingerprint.read(file) == before else { throw LibraryError.temporal(String(localized: "읽는 중에 도로 파일이 바뀌었습니다. 내보내기가 끝난 뒤 다시 선택하세요.")) }
        let credit: String
        let license: String?
        switch origin {
        case .openStreetMap: credit = "© OpenStreetMap contributors · ODbL"; license = "https://www.openstreetmap.org/copyright"
        case .synthetic: credit = "Synthetic network fixture · user declared"; license = nil
        case .other:
            credit = attribution.trimmingCharacters(in: .whitespacesAndNewlines); license = licenseURL
            guard !credit.isEmpty, credit.count <= 2000 else { throw LibraryError.temporal(String(localized: "도로망 자료의 출처를 2,000자 이내로 입력하세요.")) }
        }
        var dataset = NetworkDataset(id: UUID(), title: file.lastPathComponent, contentDigest: digest, importedAt: Date(), origin: origin,
            attribution: credit, licenseURL: license, nodeCount: graph.nodes.count, wayCount: graph.ways.count, warnings: graph.warnings,
            includesTransportWays: includeTransportWays ? true : nil)
        // The whole extent and, for a file with rail and ferry lines, the roads' own extent are worked out
        // side by side; each outcome is then used in turn as before.
        let extents = ParallelWork.mapInOrder(includeTransportWays ? [false, true] : [false]) { roadsOnly -> Swift.Result<NetworkCoverageExtent?, any Error> in
            Swift.Result { () throws -> NetworkCoverageExtent? in
                if roadsOnly { return try NetworkCoverageExtent.roadSubset(in: graph) }
                return try NetworkCoverageExtent(network: graph)
            }
        }
        dataset.coverageExtentV1 = try? extents[0].get()
        if includeTransportWays {
            do {
                dataset.roadSubsetCoverageV1 = try RoadSubsetCoverage(sourceDigest: digest,
                    extent: extents[1].get())
            } catch is CancellationError { throw CancellationError() }
            catch { /* Import is still valid without optional coverage metadata. */ }
        }
        try Task.checkCancellation()
        // An area 동선 계산 fetched can be fetched again: its bytes go to the road cache, not the library.
        let cached = dataset.title.hasPrefix(Self.automaticNetworkPrefix) && database.prepareRoadCache()
        // A fetched area is kept packed when packing makes it smaller and gives the same bytes back
        // (`RoadAreaPacking`), so the road cache stays a fraction of the areas' size.
        let packed = cached ? RoadAreaPacking.pack(data).flatMap {
            RoadAreaPacking.unpack(codec: RoadAreaPacking.lzfse, rawSize: data.count, $0) == data ? $0 : nil
        } : nil
        try database.execute("BEGIN IMMEDIATE")
        do {
            try database.insert(dataset, id: dataset.id, kind: "networkDataset")
            if let packed {
                try database.execute(Database.packedRoadTableSchema)
                try database.execute("INSERT OR REPLACE INTO cache.network_packed(source_id,sha256,codec,raw_size,bytes) VALUES(?,?,\(RoadAreaPacking.lzfse),\(data.count),?)",
                    [.text(dataset.id.uuidString), .text(digest), .data(packed)])
            } else {
                try database.execute("INSERT INTO \(cached ? "cache.network_bytes" : "evidence_raw")(source_id,sha256,bytes) VALUES(?,?,?)",
                    [.text(dataset.id.uuidString), .text(digest), .data(data)])
            }
            if cached { try database.markCurrentFormat() }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        networkCache = (RetainedRoadNetworkKey(dataset), graph)
        return dataset
    }

    public func rawNetwork(datasetID: UUID) throws -> Data {
        guard let source = try networkDatasets().first(where: { $0.id == datasetID }) else {
            throw LibraryError.temporal(String(localized: "보관된 도로망 자료가 없거나 저장 당시와 내용이 다릅니다. 확인된 보관함 백업에서 복원하세요."))
        }
        return try rawNetwork(source: source)
    }

    /// Use only with a catalog entry read in the current operation.
    func rawNetwork(source: NetworkDataset) throws -> Data {
        guard let data = try database.networkBytes(sourceID: source.id),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == source.contentDigest else {
            throw LibraryError.temporal(String(localized: "보관된 도로망 자료가 없거나 저장 당시와 내용이 다릅니다. 확인된 보관함 백업에서 복원하세요."))
        }
        noteBytesVerified(RetainedRoadNetworkKey(source))
        return data
    }

    /// `rawNetwork(source:)` for several datasets: the bytes are read and their digests checked side by
    /// side. A dataset whose bytes are missing or differ maps to nil, as `try? rawNetwork` would.
    func rawNetworks(_ sources: [NetworkDataset]) -> [RetainedRoadNetworkKey: Data?] {
        let read = zip(sources, database.networkBytes(sourceIDs: sources.map(\.id))).map { (source: $0, data: $1) }
        guard let matches = try? ParallelWork.orderedMap(read, observesTask: false, { item -> Bool in
            guard let data = item.data else { return false }
            return SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == item.source.contentDigest
        }) else { return [:] }
        var result: [RetainedRoadNetworkKey: Data?] = [:]
        for (item, matches) in zip(read, matches) {
            let key = RetainedRoadNetworkKey(item.source)
            if matches { noteBytesVerified(key); result[key] = item.data } else { result[key] = .some(nil) }
        }
        return result
    }

    /// Whether `rawNetwork(source:)` would return each dataset's bytes rather than throw, without noting
    /// any as verified. The bytes are read in turn on the library's connection a window of `width` at a
    /// time (so no more than `width` are held at once, as one at a time held one), and each window's
    /// digests are worked out side by side before the next is read. A read that fails counts as bytes
    /// that differ, as `rawNetwork(source:)` throwing does.
    func networkBytesMatch(_ sources: [NetworkDataset], width: Int) throws -> [UUID: Bool] {
        var result: [UUID: Bool] = [:]
        var start = 0
        while start < sources.count {
            try Task.checkCancellation()
            let window = Array(sources[start..<min(start + max(1, width), sources.count)])
            start += window.count
            var read: [(source: NetworkDataset, data: Data?)] = []
            for source in window {
                do { read.append((source, try database.networkBytes(sourceID: source.id))) }
                catch is CancellationError { throw CancellationError() }
                catch { read.append((source, nil)) }
            }
            let matches = try ParallelWork.orderedMap(read, width: width, observesTask: false) { item -> Bool in
                guard let data = item.data else { return false }
                return SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == item.source.contentDigest
            }
            for (item, matches) in zip(read, matches) { result[item.source.id] = matches }
        }
        return result
    }

    /// Checks that a dataset's kept bytes are there and match its digest, as `rawNetwork(source:)` does,
    /// once for each library state: a check that passed holds until the library changes. The bytes that
    /// are parsed are always checked again (`rawNetwork(source:)`).
    func checkNetworkBytes(_ source: NetworkDataset) throws {
        if bytesAlreadyVerified(RetainedRoadNetworkKey(source)) { return }
        _ = try rawNetwork(source: source)
    }

    /// `checkNetworkBytes` for many datasets at once, ahead of their own checks: those not yet checked in
    /// this library state are read in turn, a few hundred megabytes at a time, and their digests checked
    /// side by side. One whose bytes are missing, cannot be read or differ is left unchecked, for its own
    /// check to report: a read that fails here never fails the caller's work as a whole.
    /// `always` (tests): checks them even where the self-check or one worker would leave them to their own checks.
    func checkNetworkBytesAhead(_ sources: [NetworkDataset], always: Bool = false) throws {
        guard always || (RoutingTuning.keepsReads && !RoutingTuning.verifies && RoutingTuning.workers > 1) else { return }
        let unchecked = sources.filter { !bytesAlreadyVerified(RetainedRoadNetworkKey($0)) }
        guard unchecked.count > 1 else { return }
        // One batch is hashed on the other cores while the next is read: reading and hashing used to take turns.
        // At most two batches are held at once, each within half the room the one batch had.
        final class Hashed: @unchecked Sendable { var matches: [Bool]? }
        var trace = SnapshotStepTrace("verify bytes")
        var readNs: UInt64 = 0, waitNs: UInt64 = 0
        func clock() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        var batch: [(source: NetworkDataset, data: Data)] = [], bytes = 0
        var hashing: (done: DispatchGroup, sources: [NetworkDataset], result: Hashed)?
        func settle() {
            guard let current = hashing else { return }
            hashing = nil
            let waitStart = clock()
            current.done.wait()
            waitNs += clock() - waitStart
            guard let matches = current.result.matches else { return }
            for (source, matches) in zip(current.sources, matches) where matches { noteBytesVerified(RetainedRoadNetworkKey(source)) }
        }
        func hashBatch() {
            let items = batch; batch = []; bytes = 0
            settle()
            let done = DispatchGroup(), result = Hashed()
            DispatchQueue.global(qos: .userInitiated).async(group: done) {
                result.matches = try? ParallelWork.orderedMap(items, observesTask: false) { item in
                    SHA256.hash(data: item.data).map({ String(format: "%02x", $0) }).joined() == item.source.contentDigest
                }
            }
            hashing = (done, items.map(\.source), result)
        }
        do {
            for source in unchecked {
                try Task.checkCancellation()
                let readStart = clock()
                let read = (try? database.networkBytes(sourceID: source.id)) ?? nil
                readNs += clock() - readStart
                guard let data = read else { continue }
                batch.append((source, data)); bytes += data.count
                if bytes >= 128 << 20 { hashBatch() }
            }
            if !batch.isEmpty { hashBatch() }
        } catch { settle(); throw error }
        settle()
        trace.step("\(unchecked.count) areas: reading \(readNs / 1_000_000) ms, waiting for the digests \(waitNs / 1_000_000) ms")
    }

    public func network(datasetID: UUID) throws -> RoadNetwork {
        // Verify retained bytes before returning a cached graph as well.
        guard let source = try networkDatasets().first(where: { $0.id == datasetID }) else {
            throw LibraryError.temporal(String(localized: "보관된 도로망 자료가 없거나 저장 당시와 내용이 다릅니다. 확인된 보관함 백업에서 복원하세요."))
        }
        return try network(source: source)
    }

    func network(source: NetworkDataset) throws -> RoadNetwork {
        // The graph kept from bytes already checked against this digest needs no second read and hash of the whole dataset
        // (a hundreds-of-megabytes read for every move that asked), while the library has not changed since the check.
        let key = RetainedRoadNetworkKey(source)
        if let cache = networkCache, cache.key == key, bytesAlreadyVerified(key) { return cache.graph }
        // An area parsed ahead from bytes its own thread read and checked against this digest, with the library as
        // it is now, is taken as it is: reading and hashing the same bytes again here would only repeat that check.
        let began = DispatchTime.now().uptimeNanoseconds
        if RoutingTuning.keepsReads, !RoutingTuning.verifies, roadGraphs.holds(key), let graph = roadGraphs.graph(key), bytesCheckedAhead(source) {
            noteBytesVerified(key)
            let taken = takeParsedNetwork(key, source: source, graph: graph)
            NetworkTakeTiming.add(ahead: true, DispatchTime.now().uptimeNanoseconds - began)
            return taken
        }
        let waited = DispatchTime.now().uptimeNanoseconds - began
        defer { NetworkTakeTiming.add(ahead: false, DispatchTime.now().uptimeNanoseconds - began, waited: waited) }
        return try network(source: source, verifiedBytes: rawNetwork(source: source))
    }

    private func takeParsedNetwork(_ key: RetainedRoadNetworkKey, source: NetworkDataset, graph: RoadNetwork) -> RoadNetwork {
        joinedRoadAreas.adopt(source, graph)
        if let previous = networkCache?.key { roadGraphs.release(previous) }
        networkCache = (key, graph)
        return graph
    }

    func network(source: NetworkDataset, verifiedBytes data: Data) throws -> RoadNetwork {
        let key = RetainedRoadNetworkKey(source)
        if let cache = networkCache, cache.key == key { return cache.graph }
        // Parsed ahead from these same checked bytes, or for a long hop over joined areas, or parsed here;
        // kept for the joined areas of later long hops too.
        let graph = try roadGraphs.graph(key) ?? joinedRoadAreas.held(source) ?? OSMNetworkParser.parse(data, includeTransportWays: key.includesTransportWays)
        joinedRoadAreas.adopt(source, graph)
        if let previous = networkCache?.key { roadGraphs.release(previous) }
        networkCache = (key, graph)
        return graph
    }

    @discardableResult public func proposeRoadRoute(tripID: UUID, movementID: UUID, datasetID: UUID, mode: RoadMode,
        maximumSnapDistance: Double = 100, includedPointIDs: [UUID]? = nil) throws -> RoadRouteProposal {
        let workspace = try tripWorkspace(tripID: tripID)
        let routing = try routingSnapshot()
        guard let source = routing.datasets.first(where: { $0.id == datasetID }) else { throw LibraryError.temporal(String(localized: "가져온 교통망 자료를 선택하세요.")) }
        let graph = try network(datasetID: datasetID)
        let index = try roadSnapIndex(source: source, graph: graph, mode: mode)
        var verifiedTrackSources = Set<UUID>()
        let proposal = try proposeRoadRoute(workspace: workspace, movementID: movementID, source: source, mode: mode,
            maximumSnapDistance: maximumSnapDistance, includedPointIDs: includedPointIDs, index: index,
            existing: routing.proposals, trackConstraints: PhotoTrackRouteConstraints(observations:workspace.observations), verifiedTrackSources:&verifiedTrackSources)
        rememberRoadAccess(source: source, graph: graph)
        return proposal
    }

    /// The most hops one call matches. Hops of different moves are matched at the same time, so a call of many
    /// keeps every worker busy where a few leave most of them waiting for the slowest.
    public static let roadBatchLimit = 128

    /// One actor-isolated, bounded slice: verify current inputs and retained network once.
    /// Persist each result so cancellation leaves previous complete proposals available.
    /// A task the current plan no longer has (the owner saved another mode for that hop since the slice
    /// was made) is left out rather than failing the slice: the hop's own save routes its new mode.
    /// The proposals come back in task order, without the tasks left out.
    public func proposeRecallRoadRoutes(tripID: UUID, datasetID: UUID, tasks: [RecallRoadRoutingTask]) throws -> [RoadRouteProposal] {
        try proposeRecallRoadRoutes(workspace: tripWorkspace(tripID: tripID), datasetID: datasetID, tasks: tasks)
    }

    /// `joining`: other stored areas the hops are matched over together with this one (a long hop's
    /// areas across its rectangle, `RecallRegionalRoadSources.joined`); its roads are named by this area.
    func proposeRecallRoadRoutes(workspace: TripWorkspace, datasetID: UUID, tasks: [RecallRoadRoutingTask],
        joining others: [NetworkDataset] = []) throws -> [RoadRouteProposal] {
        guard (1...Self.roadBatchLimit).contains(tasks.count), Set(tasks.map(\.id)).count == tasks.count else {
            throw LibraryError.temporal(String(localized: "서로 다른 구간을 한 번에 1~\(String(describing: Self.roadBatchLimit))개씩 계산할 수 있습니다."))
        }
        let permitted = try permittedRecallRoadTasks(workspace: workspace)
        let tasks = tasks.filter { permitted.contains($0.id) }
        guard !tasks.isEmpty else { return [] }
        guard let source = try networkDatasets().first(where: { $0.id == datasetID }) else {
            throw LibraryError.temporal(String(localized: "가져온 교통망 자료를 선택하세요."))
        }
        // The area's kept bytes are checked for every slice, also when each of its hops has its road
        // saved; they are parsed into a graph only once a hop needs matching.
        let bytes = try rawNetwork(source: source)
        let trackConstraints = try photoTrackConstraints(workspace: workspace)
        var verifiedTrackSources = Set<UUID>()
        var existing = try roadProposals(for: Set(tasks.map(\.movementID)))
        // A saved walk is checked against the area's walking rings; those kept on this Mac answer it
        // without the graph. Areas joined answer it from their joined index.
        let walkingRings = others.isEmpty && tasks.contains { $0.mode == .walking } ? keptWalkingRings(source: source) : nil
        // Each hop is prepared here in task order and matched on several threads; its road is saved here
        // in task order. A hop's own earlier roads are the only saved roads its preparation looks at, so
        // the hops of one move are taken one round after another (a round holds one hop of each move),
        // each round seeing the roads the rounds before it found.
        var outcomes = [Result<RoadRouteProposal, Error>?](repeating: nil, count: tasks.count)
        var rounds: [[Int]] = [], seen: [UUID: Int] = [:]
        for (index, task) in tasks.enumerated() {
            let round = seen[task.movementID, default: 0]; seen[task.movementID] = round + 1
            if rounds.count <= round { rounds.append([]) }
            rounds[round].append(index)
        }
        let lookup = RoadPrepareLookup(workspace: workspace)
        var failed = Int.max, saved = 0, made = Set<UUID>()
        func indexFor(_ mode: RoadMode) throws -> NetworkSnapper.Index {
            others.isEmpty ? try heldRoadSnapIndex(source: source, verifiedBytes: bytes, mode: mode) : try joinedRoadSnapIndex([source] + others, mode: mode)
        }
        for round in rounds {
            // Each hop is matched on the helper threads as soon as it is prepared here, so the preparing
            // (one thread: it reads and writes the session) overlaps the matching.
            var matches: [(task: Int, request: RoadMatchRequest)] = []
            var indices: [RoadMode: NetworkSnapper.Index] = [:]
            // A round of one hop (an owner's road looked for area by area, a slice of one move) leaves the
            // other workers idle: its side-of-road trials take them instead, and keep what one by one keeps.
            let hopWidth = round.count == 1 ? routingWorkers : 1, searchWidth = routingWorkers
            // The alternatives of a hop's search take only the threads no other hop of the round holds, so
            // the last hops of a round do not keep the call waiting on one thread, and no more searches run
            // at once than there are workers.
            let threads = RoadRouter.SearchThreads(total: routingWorkers)
            let found = try ParallelWork.pipelined(width: routingWorkers, { (match: (request: RoadMatchRequest, index: NetworkSnapper.Index)) -> Result<RoadMatchOutcome, Error> in
                do {
                    return .success(try threads.holding {
                        try Self.matchRoad(match.request, index: match.index, width: hopWidth, searchWidth: searchWidth, threads: threads)
                    })
                }
                catch is CancellationError { throw CancellationError() }
                catch { return .failure(error) }
            }, feeding: { submit in
                for index in round where index < failed {
                    try Task.checkCancellation()
                    let task = tasks[index]
                    do {
                        switch try prepareRoadRoute(workspace: workspace, movementID: task.movementID, source: source, mode: task.mode,
                            maximumSnapDistance: 100, includedPointIDs: nil, index: { try indexFor(task.mode) }, existing: existing,
                            trackConstraints: trackConstraints, verifiedTrackSources: &verifiedTrackSources, persist: true,
                            omitProvablyInfeasibleSearch: false, acceptingUncertainEnds: false, keptWalkingRings: walkingRings, otherAreas: others, lookup: lookup) {
                        case .kept(let proposal): outcomes[index] = .success(proposal)
                        case .match(let request):
                            // The snap index of each mode, read once, when the first hop of the mode needs it.
                            if indices[request.mode] == nil { indices[request.mode] = try indexFor(request.mode) }
                            matches.append((index, request)); submit((request, indices[request.mode]!))
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { outcomes[index] = .failure(error); failed = min(failed, index) }
                }
            })
            for (match, outcome) in zip(matches, found) {
                switch outcome {
                case .success(let outcome):
                    let proposal = Self.roadProposal(match.request, outcome)
                    made.insert(proposal.id); outcomes[match.task] = .success(proposal)
                case .failure(let error): outcomes[match.task] = .failure(error); failed = min(failed, match.task)
                }
            }
            for index in round where index < failed {
                guard case .success(let proposal)? = outcomes[index] else { continue }
                if !existing.contains(where: { $0.id == proposal.id }) { existing.append(proposal) }
            }
            // Saved in task order: every hop up to the first not yet found.
            while saved < tasks.count, saved < failed, case .success(let proposal)? = outcomes[saved] {
                if made.contains(proposal.id) { try database.insert(proposal, id: proposal.id, kind: "roadProposal") }
                saved += 1
            }
        }
        if failed < tasks.count, case .failure(let error)? = outcomes[failed] { throw error }
        return outcomes.map { outcome -> RoadRouteProposal in
            guard case .success(let proposal)? = outcome else { preconditionFailure("every hop found") }
            return proposal
        }
    }

    /// The trip's proposals of an analysis for these moves, in the order they were saved: from the trip's
    /// own rows (`routingSnapshot`, read by the trip index), which opening the trip has just read, rather
    /// than by finding the moves' rows among every proposal of the library (`readingWholeLibrary`), which
    /// gives the same rows.
    func tripRoadProposals(tripID: UUID, analysisID: UUID, movements: Set<UUID>, readingWholeLibrary: Bool = false) throws -> [RoadRouteProposal] {
        guard !movements.isEmpty else { return [] }
        let rows = readingWholeLibrary ? try roadProposals(for: movements)
            : try routingSnapshot(tripID: tripID, analysisID: analysisID).proposals.filter { movements.contains($0.movementID) }
        return rows.filter { $0.tripID == tripID && $0.analysisID == analysisID }
    }

    func roadProposals(for movements: Set<UUID>, including proposalIDs: Set<UUID> = []) throws -> [RoadRouteProposal] {
        // Keep row ordering for the latest matching request and retain malformed
        // JSON or missing movement keys so decoding still diagnoses them.
        let rows = try database.roadProposalPayloads(movements: Set(movements.map(\.uuidString)), ids: Set(proposalIDs.map(\.uuidString)))
        return try database.decodeAll(rows, as: RoadRouteProposal.self)
    }

    /// The snap index of an area for a mode, for a hop that needs matching. The area's checked bytes are
    /// parsed only when this session holds no index for it yet: a rerun whose roads are all saved for the
    /// same requests never gets here and parses no graph.
    func heldRoadSnapIndex(source: NetworkDataset, verifiedBytes: Data, mode: RoadMode) throws -> NetworkSnapper.Index {
        if let cache = networkSnapCache, cache.key == RetainedRoadNetworkKey(source), let index = cache.indices[mode] { return index }
        parsesRoadsAhead = true
        let graph = try network(source: source, verifiedBytes: verifiedBytes)
        let index = try roadSnapIndex(source: source, graph: graph, mode: mode)
        rememberRoadAccess(source: source, graph: graph)
        return index
    }

    /// Parses the next areas of the plan ahead, on threads of their own, with the snap indexes of the
    /// modes their hops ask for: the next few areas past `datasetID` (`RoadHolding.hopAreasAhead`), within the store's
    /// room. Only once this session's matching parsed an area (a rerun whose roads are all saved parses
    /// none). An area whose bytes cannot be read here is left for the matching to meet as before.
    func parseRoadsAhead(plan: RecallRegionalRoadRoutingPlan, after datasetID: UUID) throws {
        guard parsesRoadsAhead, routingWorkers > 1, let at = plan.datasetOrder.firstIndex(of: datasetID) else { return }
        var modes: [UUID: Set<RoadMode>] = [:]
        for assignment in plan.assignments { for id in assignment.datasetIDs { modes[id, default: []].insert(assignment.task.mode) } }
        let datasets = Dictionary(try networkDatasets().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ahead = 0
        for id in plan.datasetOrder[(at + 1)...] where ahead < min(routingWorkers, roadHolding.hopAreasAhead) {
            guard let wanted = modes[id], let source = datasets[id], plan.datasetDigests[id] == source.contentDigest else { continue }
            ahead += 1
            let key = RetainedRoadNetworkKey(source)
            if networkCache?.key == key || roadGraphs.holds(key) { continue }
            guard let bytes = try? rawNetwork(source: source) else { continue }
            roadGraphs.parseAhead(key, bytes: bytes, nodeCount: source.nodeCount, modes: wanted.sorted { $0.rawValue < $1.rawValue })
        }
    }

    /// The walking rings of an area, as the unconstrained walking index has them, from what this session
    /// or this Mac already keeps; nil when only parsing the area would tell.
    func keptWalkingRings(source: NetworkDataset) -> Set<Int64>? {
        let key = RetainedRoadNetworkKey(source)
        if let cache = networkSnapCache, cache.key == key, let index = cache.indices[.walking] { return index.uncertainWalkingRings }
        if let cached = restrictedRoadWayCache[key] { return cached.walkingRings }
        guard let saved = RoadAccessDiskCache.read(key, in: roadAccessDirectory) else { return nil }
        if restrictedRoadWayCache.count >= 8 { restrictedRoadWayCache.removeAll() }
        restrictedRoadWayCache[key] = saved
        return saved.walkingRings
    }

    func roadSnapIndex(source: NetworkDataset, graph: RoadNetwork, mode: RoadMode) throws -> NetworkSnapper.Index {
        let key = RetainedRoadNetworkKey(source)
        if let cache = networkSnapCache, cache.key == key, let index = cache.indices[mode] { return index }
        let index = try roadGraphs.index(key, mode: mode) ?? NetworkSnapper.Index(network: graph, mode: mode, selection: .componentCoverage)
        if networkSnapCache?.key != key { networkSnapCache = (key, [:]) }
        networkSnapCache?.indices[mode] = index
        return index
    }

    // Shared actor-isolated kernel. Draft preparation must explicitly disable persistence.
    // `index` is only taken when the hop is matched (or a saved walk is compared with the walkways):
    // a road already saved for the same request comes back without the area's graph being read.
    func proposeRoadRoute(workspace: TripWorkspace, movementID: UUID, source: NetworkDataset, mode: RoadMode,
        maximumSnapDistance: Double, includedPointIDs: [UUID]?, index loadIndex: @autoclosure () throws -> NetworkSnapper.Index,
        existing: [RoadRouteProposal],
        trackConstraints: PhotoTrackRouteConstraints, verifiedTrackSources: inout Set<UUID>, persist: Bool = true,
        omitProvablyInfeasibleSearch: Bool = false, acceptingUncertainEnds: Bool = false,
        keptWalkingRings: Set<Int64>? = nil, otherAreas: [NetworkDataset] = [], onUnmatched: (([Int]) -> Void)? = nil,
        ownerNote: String? = nil, snapLimits: [UUID: Double]? = nil) throws -> RoadRouteProposal {
        var loadedIndex: NetworkSnapper.Index?
        func snapIndex() throws -> NetworkSnapper.Index {
            if let loadedIndex { return loadedIndex }
            let index = try loadIndex()
            loadedIndex = index
            return index
        }
        switch try prepareRoadRoute(workspace: workspace, movementID: movementID, source: source, mode: mode,
            maximumSnapDistance: maximumSnapDistance, includedPointIDs: includedPointIDs, index: snapIndex, existing: existing,
            trackConstraints: trackConstraints, verifiedTrackSources: &verifiedTrackSources, persist: persist,
            omitProvablyInfeasibleSearch: omitProvablyInfeasibleSearch, acceptingUncertainEnds: acceptingUncertainEnds,
            keptWalkingRings: keptWalkingRings, otherAreas: otherAreas, ownerNote: ownerNote, snapLimits: snapLimits) {
        case .kept(let proposal): return proposal
        case .match(let request):
            let outcome = try Self.matchRoad(request, index: snapIndex(), width: routingWorkers)
            if let missing = outcome.unmatched { onUnmatched?(missing) }
            let proposal = Self.roadProposal(request, outcome)
            if persist { try database.insert(proposal, id: proposal.id, kind: "roadProposal") }
            return proposal
        }
    }

    /// What matching one hop on a network needs, read from the workspace on the library session: the
    /// positions, the rules and the request it is saved under. Matching it (`matchRoad`) reads nothing else.
    struct RoadMatchRequest {
        let tripID: UUID, analysisID: UUID, analysisSignature: String, movementID: UUID
        let datasetID: UUID, datasetDigest: String
        /// The areas other than `datasetID` the hop is matched over joined.
        let otherAreas: [RoadRouteProposal.Area]
        let mode: RoadMode
        let maximumSnapDistance: Double
        let includedPointIDs: [UUID]?
        let points: [TrackObservation]
        let selectionUnknownReason: String?
        let supportingTrackPoints: [TrackObservation]?
        let persist: Bool
        let omitProvablyInfeasibleSearch: Bool
        let trusted: Set<UUID>
        let legSeconds: [TimeInterval]
        let signature: String
        let isPartial: Bool
        /// The owner's rules the hop is matched under (`LibrarySession.ownerRules`): only for a move the
        /// owner gave a walk, drive or ride, joined by itself, and for an automatic long drive matched again
        /// over its wider ring (`LibrarySession.widenedRules`). Nil for every other automatic hop.
        var ownerNote: String? = nil
        /// Each position's own snap radius, in `points` order, none above `maximumSnapDistance`: an end of
        /// an owner's move whose photo states a wider error than the rest. Nil: `maximumSnapDistance` for all.
        var snapLimits: [Double]? = nil
        /// What the request is signed with in place of the area's digest, for an owner's hop (`ownerNote`).
        var ownerRequestDigest: String? = nil
    }
    /// What matching found: the options, or why there is none.
    struct RoadMatchOutcome {
        let options: [RoadRouteOption]
        let unknown: String?
        let discontinuity: Bool
        let adjustments: [RoadPositionAdjustment]
        /// The positions with no way within the snap distance, when that is why there is no road.
        let unmatched: [Int]?
    }
    /// Where a trip's observations and the analysis' moves are, found once for the hops of one batch
    /// instead of by a pass over all of them for every hop. Absent when an id is there twice.
    struct RoadPrepareLookup: Sendable {
        private let positions: [UUID: Int]
        private let movements: [UUID: Int]
        init?(workspace: TripWorkspace) {
            var positions: [UUID: Int] = [:], movements: [UUID: Int] = [:]
            positions.reserveCapacity(workspace.observations.count)
            for (index, observation) in workspace.observations.enumerated() {
                guard positions.updateValue(index, forKey: observation.id) == nil else { return nil }
            }
            for (index, movement) in (workspace.analysis?.movements ?? []).enumerated() where movements[movement.id] == nil { movements[movement.id] = index }
            self.positions = positions; self.movements = movements
        }
        func movement(_ id: UUID, in analysis: TripAnalysis) -> MovementCandidate? { movements[id].map { analysis.movements[$0] } }
        /// The observations of `ids`, in the order of the workspace.
        func observations(_ ids: Set<UUID>, in workspace: TripWorkspace) -> [TrackObservation] {
            ids.compactMap { positions[$0] }.sorted().map { workspace.observations[$0] }
        }
    }

    enum RoadRoutePreparation {
        /// A road saved for the same request: it is the answer.
        case kept(RoadRouteProposal)
        case match(RoadMatchRequest)
    }

    /// Everything of a hop's road request that reads the workspace, the owner's choices and the roads
    /// saved for it: the road already saved for the same request, or what to match.
    func prepareRoadRoute(workspace: TripWorkspace, movementID: UUID, source: NetworkDataset, mode: RoadMode,
        maximumSnapDistance: Double, includedPointIDs: [UUID]?, index snapIndex: () throws -> NetworkSnapper.Index,
        existing: [RoadRouteProposal],
        trackConstraints: PhotoTrackRouteConstraints, verifiedTrackSources: inout Set<UUID>, persist: Bool,
        omitProvablyInfeasibleSearch: Bool, acceptingUncertainEnds: Bool,
        keptWalkingRings: Set<Int64>?, otherAreas: [NetworkDataset] = [], lookup: RoadPrepareLookup? = nil,
        ownerNote: String? = nil, snapLimits: [UUID: Double]? = nil) throws -> RoadRoutePreparation {
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale,
              let movement = lookup?.movement(movementID, in: analysis) ?? analysis.movements.first(where: { $0.id == movementID }) else {
            throw LibraryError.temporal(String(localized: "최근 분석의 이동 또는 미확인 구간과 가져온 교통망 자료를 선택하세요."))
        }
        let baseIDs = Set(movement.pointIDs)
        let base = lookup?.observations(baseIDs, in: workspace) ?? workspace.observations.filter { baseIDs.contains($0.id) }
        let selection = try trackConstraints.select(photoPoints:base)
        try verifyRoutingTrackSupport(selection.supportingTrackPoints,verified:&verifiedTrackSources)
        let permitted = Set(selection.points.map(\.id)).union(movement.pointIDs)
        let requested = Set(includedPointIDs ?? selection.points.map(\.id))
        guard requested.isSubset(of: permitted), requested.count >= 2 else { throw LibraryError.temporal(String(localized: "이 구간 안에서 위치 기록을 두 개 이상 선택하세요.")) }
        let points = (lookup?.observations(requested, in: workspace) ?? workspace.observations.filter { requested.contains($0.id) }).sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp }
        guard points.count == requested.count, points.allSatisfy({ $0.origin != .timelineDerived }), maximumSnapDistance.isFinite, (0...1000).contains(maximumSnapDistance) else {
            throw LibraryError.temporal(String(localized: "기록된 위치를 사용하고, 도로와의 연결 허용 거리를 0~1,000m 사이로 설정하세요."))
        }
        // A wide position cannot anchor a match through the move's photos. The two ends of a move the
        // owner gave a mode can: they are joined within the snap distance of the moved position. Whether
        // the road fits the photo times is judged from that moved position alone, not its radius, so the
        // verdict can be off by up to the radius; the line is dashed either way.
        let uncertainEnds = points.contains(where: TripAnalyzer.isUncertainPhotoCorrection)
        if uncertainEnds {
            let ends = RecallOnlineRoadPlan.forcedEndpoints(base)
            guard acceptingUncertainEnds, let ends, points.map(\.id) == [ends.first.id, ends.last.id] else {
                throw LibraryError.temporal(String(localized: "범위가200m를 넘는 직접 연결한 장소·검토한 사진 위치는 정확한 경로 기준점으로 사용할 수 없습니다. 위치를 더 정밀하게 검토하세요."))
            }
        }
        let hasTrackContext = !selection.supportingTrackPoints.isEmpty || selection.unknownReason != nil
        // The photos the owner trusts as recorded are never moved, and are part of what is asked for.
        let trusted = try trustedRecordedPhotoIDs(tripID: workspace.revision.trip.id)
        // A road over several areas joined is asked for under all of them.
        // A road matched under the owner's rules (`ownerNote`) is asked under them too, so no road an
        // automatic hop saved is taken for it, nor it for one.
        // Positions with radii of their own are asked under them too.
        let limits = snapLimits.map { radii in points.map { min(maximumSnapDistance, radii[$0.id] ?? maximumSnapDistance) } }
            .flatMap { $0.allSatisfy { $0 == maximumSnapDistance } ? nil : $0 }
        let datasetDigest = (otherAreas.isEmpty ? source.contentDigest : RecallRegionalRoadSources.joinedDigest([source] + otherAreas))
            + (ownerNote.map { "|" + $0 } ?? "") + (limits.map { "|snap:" + $0.map { String(Int($0.rounded())) }.joined(separator: ",") } ?? "")
        let signatures = try Self.roadRequestSignatures(analysisID: analysis.id, movementID: movementID, datasetDigest: datasetDigest,
            mode: mode, radius: maximumSnapDistance, points: points,
            supportPointIDs: hasTrackContext ? selection.supportingTrackPoints.map(\.id) : nil, trustedPhotoIDs: trusted)
        let signature = signatures.current
        let sideRule = RoadSideCorrection.Rule.road(mode)
        let legSeconds = zip(points, points.dropFirst()).map { $1.timestamp.timeIntervalSince($0.timestamp) }
        func needsWalkComparison(_ proposal: RoadRouteProposal) throws -> Bool {
            guard mode == .walking, let option = proposal.options.first(where: { $0.path.feasibleUnderProfile == true }),
                  option.pedestrianMatch == nil else { return false }
            // Only for an unconstrained index (`keptWalkingRings` is its rings, given by the caller).
            return try !(keptWalkingRings ?? snapIndex().uncertainWalkingRings).isDisjoint(with: option.path.wayIDs)
        }
        /// The saved road is the detour the rule looks for.
        func showsSign(_ proposal: RoadRouteProposal) -> Bool {
            proposal.options.first.map {
                !RoadSideCorrection.signs(points: proposal.points, durations: legSeconds, path: $0.path, rule: sideRule).isEmpty
            } ?? false
        }
        let walkwaySignature = signature + RoadRequestSignatures.walkway
        if mode == .walking, let compared = existing.last(where: { $0.requestSignature == walkwaySignature }) { return .kept(compared) }
        // A saved road counts only when an earlier node rule did not leave it empty.
        let existing = existing.filter { !$0.mayJoinUnderCurrentNodeRules }
        if let proposal = existing.last(where: { $0.requestSignature == signature && $0.hasCurrentTiming }), try !needsWalkComparison(proposal) { return .kept(proposal) }
        // A road saved before the owner trusted one of its positions as recorded stands when none of
        // those positions was moved for it: holding them would have given the same road.
        if let untrusted = signatures.untrusted {
            func stands(_ proposal: RoadRouteProposal) -> Bool {
                !(proposal.positionAdjustments ?? []).contains { move in
                    points.contains { $0.id == move.observationID && !RoadSideCorrection.isMovable($0, trustedPhotoIDs: trusted) }
                }
            }
            if mode == .walking, let compared = existing.last(where: { $0.requestSignature == untrusted + RoadRequestSignatures.walkway }),
               stands(compared) { return .kept(compared) }
            if let proposal = existing.last(where: { $0.requestSignature == untrusted && $0.hasCurrentTiming }), stands(proposal),
               try !needsWalkComparison(proposal) { return .kept(proposal) }
        }
        // A road found under an earlier version of that rule is kept, unless a position was moved for
        // it or it is the detour the rule looks for: only such a move is matched again.
        if let kept = try existing.last(where: { proposal in
            let compared = mode == .walking && signatures.priorSide.contains { proposal.requestSignature == $0 + RoadRequestSignatures.walkway }
            guard try compared || (signatures.priorSide.contains(proposal.requestSignature) && !needsWalkComparison(proposal)),
                  proposal.hasCurrentTiming, proposal.positionAdjustments == nil else { return false }
            return !showsSign(proposal)
        }) { return .kept(kept) }
        // The same for a road from before any such rule, under whichever earlier signature it has:
        // one that shows the sign is matched again, once, and saved under the current signature.
        if let usable = try existing.last(where: { proposal in
            let valid = proposal.options.first(where: { $0.path.feasibleUnderProfile == true })
            let earlier = (proposal.requestSignature == signatures.priorEndpoint && valid != nil) ||
                ((proposal.requestSignature == signatures.previousRepeat || proposal.requestSignature == signatures.previousTimeBudget) && valid != nil) ||
                ((proposal.requestSignature == signatures.previous || proposal.requestSignature == signatures.previousTimed) &&
                    valid?.path.repeatedDirectedEdgeCount == 0)
            guard earlier, proposal.hasCurrentTiming, !showsSign(proposal) else { return false }
            return try !needsWalkComparison(proposal)
        }) { return .kept(usable) }
        var request = RoadMatchRequest(tripID: workspace.revision.trip.id, analysisID: analysis.id, analysisSignature: analysis.inputSignature,
            movementID: movementID, datasetID: source.id, datasetDigest: source.contentDigest,
            otherAreas: otherAreas.map { .init(id: $0.id, digest: $0.contentDigest) }, mode: mode,
            maximumSnapDistance: maximumSnapDistance, includedPointIDs: includedPointIDs, points: points,
            selectionUnknownReason: selection.unknownReason, supportingTrackPoints: hasTrackContext ? selection.supportingTrackPoints : nil,
            persist: persist, omitProvablyInfeasibleSearch: omitProvablyInfeasibleSearch, trusted: trusted, legSeconds: legSeconds,
            signature: signature, isPartial: requested != permitted || (includedPointIDs != nil && selection.unknownReason != nil))
        request.ownerNote = ownerNote
        request.snapLimits = limits
        if ownerNote != nil { request.ownerRequestDigest = datasetDigest }
        return .match(request)
    }

    /// Matches a prepared hop on a network's snap index. Reads nothing but its arguments, so hops of a
    /// slice are matched on several threads and give what one after another gives.
    /// `width`: threads its side-of-road trials may take; `searchWidth` (`width` unless given): threads the
    /// alternatives of its search may take, of those `threads` has free when given. None changes what is found.
    static func matchRoad(_ request: RoadMatchRequest, index: NetworkSnapper.Index, width: Int = 1, searchWidth: Int? = nil,
                          threads: RoadRouter.SearchThreads? = nil) throws -> RoadMatchOutcome {
        let points = request.points, mode = request.mode, maximumSnapDistance = request.maximumSnapDistance
        let includedPointIDs = request.includedPointIDs, persist = request.persist
        let omitProvablyInfeasibleSearch = request.omitProvablyInfeasibleSearch, trusted = request.trusted
        let legSeconds = request.legSeconds, sideRule = RoadSideCorrection.Rule.road(mode)
        var unmatched: [Int]?

        let attachment = try index.attach(points.map(\.coordinate), maximumDistance: maximumSnapDistance, limits: request.snapLimits)
        let missing = attachment.snaps.indices.filter { attachment.snaps[$0].isEmpty }
        var options: [RoadRouteOption] = []
        let unknown: String?
        var discontinuity = false
        var adjustments: [RoadPositionAdjustment] = []
        if includedPointIDs == nil, let reason = request.selectionUnknownReason {
            unknown = reason
        } else if !missing.isEmpty {
            unmatched = missing
            unknown = "\(missing.count) of \(points.count) observations have no eligible edge within \(Int(maximumSnapDistance)) m. No route is invented across unmatched observations."
        } else if attachment.provenDisconnected {
            discontinuity = true
            unknown = "기록 지점 주변에 연결 가능한 길은 있지만, 보관한 자료에서는 모두를 잇는 도로망이 없습니다."
        } else if !persist, omitProvablyInfeasibleSearch,
                  RoadRouter.exceedsStraightDistanceTimeBound(points, mode: mode, maximumSnapDistance: maximumSnapDistance) {
            unknown = RecallRoadSourcePreview.timeLowerBoundReason
        } else {
            let durations = legSeconds
            // `width`: threads the search's alternatives may take (`RoadRouter.boundedMatchedCandidates`); the paths are the same.
            func search(_ match: NetworkAttachment, width: Int = 1) throws -> (paths: [NetworkPath], unknownReason: String?) {
                let choices = match.snaps.map { group in Dictionary(group.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min) }
                return try RoadRouter.captureSearch {
                    try RoadRouter.matchedCandidates(in: match.network, waypointChoices: choices, mode: mode,
                        legDurations: durations, preferLessRepeatedRoad: true, ownerChosen: request.ownerNote != nil, base: match.base,
                        width: width, threads: width > 1 ? threads : nil)
                }
            }
            var matched = attachment
            var result = try search(matched, width: searchWidth ?? width)
            if result.paths.isEmpty, result.unknownReason == nil, mode == .driving,
               let extra = try index.additionalEndpointChoices(points.map(\.coordinate), radius: maximumSnapDistance, primary: attachment,
                   limits: request.snapLimits) {
                matched = extra
                result = try search(extra, width: searchWidth ?? width)
            }
            // A position on the wrong way for its means of travel (the other carriageway, the far bank,
            // the other street of a one-way pair): the match goes to where the two ways join and back,
            // farther than the recorded time allows or several times the way past the position. Such
            // positions may then use another way a few metres off, and the match is kept only when it
            // clearly fits. The ways are those this mode may use; the speeds are this mode's own.
            if result.unknownReason == nil, let first = result.paths.first,
               let corrected = try RoadSideCorrection.correct(first, matched: matched, points: points, durations: durations, rule: sideRule,
                   maximumSnapDistance: maximumSnapDistance, index: index,
                   trustedPhotoIDs: { trusted }, width: width, limits: request.snapLimits,
                   search: { match, limit in
                       guard let limit else {
                           let again = try search(match)
                           return again.unknownReason == nil ? again.paths : nil
                       }
                       return try RoadRouter.captureSearch {
                           try RoadRouter.matchedCandidates(in: match.network, waypointChoices: match.snaps.map { group in
                               Dictionary(group.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min)
                           }, mode: mode, legDurations: durations, limit: limit, base: match.base)
                       }.paths
                   }) {
                matched = corrected.attachment; result = (corrected.paths, nil); adjustments = corrected.adjustments
            }
            let paths = result.paths
            options = paths.filter { $0.geometry.count >= 2 && $0.distanceMeters > 0 }.map { path in
                let selected = zip(matched.snaps, path.waypointNodeIDs).compactMap { group, id in group.first { $0.nodeID == id } }
                return RoadRouteOption(path: path, snaps: selected)
            }
            if mode == .walking {
                options = try PedestrianRoadProfile.compare(options: options, points: points,
                    radius: maximumSnapDistance, index: index)
                // A walkway preferred to the corrected road is matched from the recorded positions:
                // only the moves the first choice still uses are kept.
                if !adjustments.isEmpty, let shown = options.first {
                    adjustments = shown.snaps.count == points.count ? adjustments.filter { move in
                        zip(points, shown.snaps).contains { $0.id == move.observationID && $1.coordinate == move.placed }
                    } : []
                }
            }
            if let stopped = result.unknownReason { unknown = stopped }
            else if !options.isEmpty { unknown = nil }
            else if paths.isEmpty {
                discontinuity = true
                unknown = "이 자료의 통행 방향과 접근·회전 조건을 적용하면 선택한 도로 지점들을 순서대로 이을 수 없습니다."
            } else if paths.allSatisfy({ $0.waypointNodeIDs.count == points.count && Set($0.waypointNodeIDs).count == 1 && $0.distanceMeters == 0 }) {
                unknown = "선택된 도로 지점이 한 곳으로 겹쳤습니다. 이 계산으로는 이동 경로를 구분할 수 없습니다."
            } else {
                unknown = "계산 결과에 표시할 수 있는 도로 경로가 없습니다."
            }
        }
        return RoadMatchOutcome(options: options, unknown: unknown, discontinuity: discontinuity, adjustments: adjustments, unmatched: unmatched)
    }

    /// The proposal a match gives, as it is saved.
    static func roadProposal(_ request: RoadMatchRequest, _ outcome: RoadMatchOutcome) -> RoadRouteProposal {
        let options = outcome.options, mode = request.mode
        var proposal = RoadRouteProposal(id: UUID(), tripID: request.tripID, analysisID: request.analysisID, analysisSignature: request.analysisSignature, movementID: request.movementID,
            datasetID: request.datasetID, datasetDigest: request.datasetDigest, mode: mode, maximumSnapDistance: request.maximumSnapDistance,
            requestSignature: options.contains(where: { $0.pedestrianMatch != nil }) ? request.signature + RoadRequestSignatures.walkway : request.signature,
            points: request.points, isPartial: request.isPartial, options: options, unknownReason: outcome.unknown, createdAt: Date())
        proposal.networkDiscontinuity = outcome.discontinuity ? true : nil
        proposal.supportingTrackPoints = request.supportingTrackPoints
        if mode == .driving { proposal.drivingTimingVersion = DrivingTimingProfile.version }
        proposal.nodeRulesVersion = NetworkAccess.nodeRulesVersion
        proposal.joinedAreasVersion = request.ownerNote.map {
            $0.hasPrefix(RecallRegionalRoadSources.widenedJoinedVersion) ? RecallRegionalRoadSources.widenedJoinedVersion : RecallRegionalRoadSources.ownerJoinedVersion
        } ?? RecallRegionalRoadSources.joinedVersion
        if !request.otherAreas.isEmpty { proposal.otherAreas = request.otherAreas }
        proposal.ownerRequestDigest = request.ownerRequestDigest
        if !outcome.adjustments.isEmpty { proposal.positionAdjustments = outcome.adjustments }
        return proposal
    }

    public func exportReviewedRoadRoute(proposalID: UUID, to folder: URL) throws -> URL {
        let snapshot = try routingSnapshot()
        guard let proposal = snapshot.proposals.first(where: { $0.id == proposalID }), let review = snapshot.review(for: proposalID),
              let pathID = review.pathID, let option = proposal.options.first(where: { $0.id == pathID }),
              let source = snapshot.datasets.first(where: { $0.id == proposal.datasetID }) else { throw LibraryError.temporal(String(localized: "내보내기 전에 경로 후보를 검토하세요.")) }
        let workspace = try tripWorkspace(tripID: proposal.tripID)
        guard proposal.hasCurrentTiming else { throw LibraryError.temporal(String(localized: "이전 차량 속도 기준으로 계산한 경로입니다. 새 기준으로 다시 계산하고 검토한 뒤 내보내세요.")) }
        guard !workspace.isAnalysisStale, workspace.analysis?.id == proposal.analysisID else { throw LibraryError.temporal(String(localized: "여행 자료가 바뀌기 전에 검토한 경로입니다. 다시 계산하고 검토한 뒤 내보내세요.")) }
        _ = try rawNetwork(datasetID: source.id)
        var properties: [String: Any] = ["evidenceState": "inferred", "reviewID": review.id.uuidString, "reason": review.reason,
            "proposalID": proposal.id.uuidString, "analysisID": proposal.analysisID.uuidString, "mode": proposal.mode.rawValue,
            "partialObservationSelection": proposal.isPartial, "networkSHA256": source.contentDigest, "attribution": source.attribution,
            "method": option.path.method, "assumptions": option.path.assumptions, "wayIDs": option.path.wayIDs.map(String.init),
            "observationIDs": proposal.points.map { $0.id.uuidString }, "snapDistancesMeters": option.snaps.map(\.distanceMeters)]
        if let license = source.licenseURL { properties["licenseURL"] = license }
        let provenance = try journalObservationProvenance(proposal.points + (proposal.supportingTrackPoints ?? []))
        properties["sourceSHA256"] = provenance.digests
        if !provenance.mapPlaces.isEmpty {
            properties["photoMapPlaces"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(provenance.mapPlaces))
        }
        if proposal.isPartial, let first = proposal.points.first, let last = proposal.points.last {
            let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            properties["startUTC"] = formatter.string(from: first.timestamp)
            properties["endUTC"] = formatter.string(from: last.timestamp)
        }
        if let support = proposal.supportingTrackPoints {
            properties["supportingTrackObservationIDs"] = support.map { $0.id.uuidString }
            properties["constraintMethod"] = "photo-track-network-v1; recorded/reported track, not Timeline semantic places"
        }
        properties["observationOrigins"] = proposal.points.map { $0.origin.rawValue }
        properties["analysisInputSHA256"] = proposal.analysisSignature
        let feature: [String: Any] = ["type": "Feature", "geometry": ["type": "LineString", "coordinates": option.path.geometry.map { [$0.longitude, $0.latitude] }], "properties": properties]
        let data = try JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": [feature]], options: [.prettyPrinted, .sortedKeys])
        let access = ScopedAccess(folder)
        defer { withExtendedLifetime(access) {} }
        try validateExternalExportDestination(folder)
        let output = try SafePath.resolve("Route-\(proposal.id.uuidString)-\(review.id.uuidString).geojson", under: folder)
        try ExclusiveFileExport.write(data, to: output)
        return output
    }
    public func exportNetwork(datasetID: UUID, to folder: URL) throws -> URL {
        let data = try rawNetwork(datasetID: datasetID)
        let access = ScopedAccess(folder)
        defer { withExtendedLifetime(access) {} }
        try validateExternalExportDestination(folder)
        let ext = OSMFileContents.isGzip(data) ? "osm.gz" : "osm"
        let output = try SafePath.resolve("Network-\(datasetID.uuidString).\(ext)", under: folder)
        try ExclusiveFileExport.write(data, to: output)
        return output
    }
}


/// How the areas the session takes were found (TRAILBACK_SNAPSHOT_TRACE): taken from the ones parsed ahead, or read again here.
enum NetworkTakeTiming {
    private static let on = ProcessInfo.processInfo.environment["TRAILBACK_SNAPSHOT_TRACE"] != nil
    private static let lock = NSLock()
    nonisolated(unsafe) private static var taken = 0, takenNs: UInt64 = 0, again = 0, againNs: UInt64 = 0, waitedNs: UInt64 = 0
    static func add(ahead: Bool, _ ns: UInt64, waited: UInt64 = 0) {
        guard on else { return }
        lock.lock(); defer { lock.unlock() }
        if ahead { taken += 1; takenNs += ns } else { again += 1; againNs += ns; waitedNs += waited }
    }
    static func line() -> String {
        guard on else { return "" }
        lock.lock(); defer { lock.unlock() }
        let text = "areas taken: \(taken) from ahead (\(takenNs / 1_000_000) ms), \(again) read again (\(againNs / 1_000_000) ms, of which \(waitedNs / 1_000_000) ms waiting for a parse)"
        taken = 0; takenNs = 0; again = 0; againNs = 0; waitedNs = 0
        return text
    }
}
