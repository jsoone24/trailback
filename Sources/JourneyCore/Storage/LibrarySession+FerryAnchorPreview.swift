import Foundation
import CryptoKit

/// A named map source and two observed anchors support a crossing hypothesis.
public struct FerryAnchorPreview: Sendable {
    public let tripRevisionID: UUID
    public let analysisID: UUID
    public let departure: TrackObservation
    public let arrival: TrackObservation
    public let interveningObservationCount: Int
    public let source: NetworkDataset
    public let paths: [TransportNetworkPath]
    public let failure: String?
    var references: [Int64: FerryPassageReference] = [:]

    public func showingOnly(_ path: TransportNetworkPath) -> Self? {
        guard let member = paths.first(where: { $0.id == path.id && $0.matchesComputation(path) }) else { return nil }
        return Self(tripRevisionID: tripRevisionID, analysisID: analysisID, departure: departure, arrival: arrival,
                    interveningObservationCount: interveningObservationCount, source: source, paths: [member],
                    failure: failure, references: references)
    }
    public func serviceName(for path: TransportNetworkPath) -> String? {
        let names = Set(path.wayIDs.compactMap { references[$0]?.name }.filter { !$0.isEmpty })
        return names.isEmpty ? nil : names.sorted().joined(separator: " · ")
    }
    /// A single mapped way has known ends. Mixed-way and circular features
    /// do not establish where the full service starts or finishes.
    public func onlyPartOfMappedWay(_ path: TransportNetworkPath) -> Bool {
        guard let id = path.wayIDs.first, path.wayIDs.allSatisfy({ $0 == id }) else { return false }
        return references[id]?.spansEnds(from: departure.coordinate, to: arrival.coordinate) == false
    }
    public func publishedSeconds(for path: TransportNetworkPath) -> TimeInterval? {
        guard let way = path.wayIDs.first, path.wayIDs.allSatisfy({ $0 == way }) else { return nil }
        return references[way]?.wholeWaySeconds(from: departure.coordinate, to: arrival.coordinate)
    }
    public func conflictsWithPublishedDuration(_ path: TransportNetworkPath) -> Bool {
        // A mapped duration is approximate. Flag only a large discrepancy.
        publishedSeconds(for: path).map { arrival.timestamp.timeIntervalSince(departure.timestamp) < $0 / 2 } ?? false
    }
}

public struct FerryAnchorDiscovery: Sendable {
    public static let maximumElapsedSeconds: TimeInterval = 90 * 60

    /// A candidate belongs to its departure day. Only the arrival search
    /// extends beyond the boundary, using the same limit as the pair search.
    public static func includesAnchor(_ point: TrackObservation, departingOn day: TripRecallDay) -> Bool {
        point.origin != .timelineDerived && (point.accuracyMeters ?? 0) <= 200 &&
            point.timestamp >= day.interval.start &&
            point.timestamp < day.interval.end.addingTimeInterval(maximumElapsedSeconds)
    }

    public let previews: [FerryAnchorPreview]
    public let checkedSourceCount: Int
    public let unavailableSourceCount: Int
}

extension LibrarySession {
    /// Does not alter the analysis, snap intervening observations, or record a boarding.
    public func previewFerryBetweenAnchors(tripID: UUID, departureID: UUID, arrivalID: UUID,
                                           datasetID: UUID) throws -> FerryAnchorPreview {
        try Task.checkCancellation()
        let workspace = try tripWorkspace(tripID: tripID)
        guard let source = try networkDatasets().first(where: { $0.id == datasetID }) else {
            throw LibraryError.temporal(String(localized: "보관한 항로 자료를 다시 선택하세요."))
        }
        return try compareFerryAnchors(in: workspace, departureID: departureID, arrivalID: arrivalID,
            graph: network(datasetID: datasetID), source: source)
    }

    func compareFerryAnchors(in workspace: TripWorkspace, departureID: UUID, arrivalID: UUID,
                                     graph: RoadNetwork, source: NetworkDataset) throws -> FerryAnchorPreview {
        guard !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis,
              let departure = workspace.observations.first(where: { $0.id == departureID }),
              let arrival = workspace.observations.first(where: { $0.id == arrivalID }),
              departure.timestamp < arrival.timestamp else {
            throw LibraryError.temporal(String(localized: "현재 분석에서 시간순으로 두 위치 기록을 선택하세요."))
        }
        _ = try RecallRouteStageInput(points: [departure, arrival])
        var verified = Set<UUID>()
        try verifyRoutingTrackSupport([departure, arrival].filter { $0.origin.isTrackEvidence }, verified: &verified)
        let result = try TransportNetworkRouter.evaluate(in: graph, mode: .ferry,
            points: [departure, arrival], maximumSnapDistance: 100)
        let intervening = workspace.observations.count {
            departure.timestamp < $0.timestamp && $0.timestamp < arrival.timestamp
        }
        return FerryAnchorPreview(tripRevisionID: workspace.revision.id, analysisID: analysis.id,
            departure: departure, arrival: arrival, interveningObservationCount: intervening,
            source: source, paths: result.paths, failure: result.failure, references: FerryPassageReference.references(in: graph))
    }

    /// Finds observed anchors near opposite ends of simple retained ferry
    /// components. Results are preview-only and do not establish boarding.
    public func suggestFerryAnchorPreviews(tripID: UUID, expectedAnalysisID: UUID, day: TripRecallDay,
                                           datasetID: UUID) throws -> [FerryAnchorPreview] {
        let workspace = try tripWorkspace(tripID: tripID)
        guard !workspace.isHistorical, !workspace.isAnalysisStale, workspace.analysis?.id == expectedAnalysisID,
              let source = try networkDatasets().first(where: { $0.id == datasetID && $0.includesTransportWays == true }) else {
            throw LibraryError.temporal(String(localized: "현재 여행의 최신 분석과 보관된 항로 자료를 선택하세요."))
        }
        let points = try ferryDiscoveryPoints(in: workspace, day: day)
        return try ferryAnchorPreviews(workspace: workspace, analysisID: expectedAnalysisID, day: day, points: points, source: source)
    }

    /// Searches retained transport sources near this day's anchors without
    /// selecting a source or persisting any crossing hypothesis.
    public func discoverFerryAnchorPreviews(tripID: UUID, expectedAnalysisID: UUID,
        day: TripRecallDay) throws -> FerryAnchorDiscovery {
        try searchRetainedFerryAnchors(tripID: tripID, expectedAnalysisID: expectedAnalysisID, day: day,
                                      includeTimeConflicts: false, covering: nil)
    }

    /// Explicit evidence inspection only. Unlike route discovery, the result
    /// may contain geometries contradicted by the source's own duration.
    public func compareFerryPassages(tripID: UUID, expectedAnalysisID: UUID, day: TripRecallDay,
                                    covering interval: DateInterval?) throws -> (passages: [FerryAnchorPreview], unavailable: Int) {
        let result = try searchRetainedFerryAnchors(tripID: tripID, expectedAnalysisID: expectedAnalysisID,
            day: day, includeTimeConflicts: true, covering: interval)
        return (result.previews, result.unavailableSourceCount)
    }

    private func searchRetainedFerryAnchors(tripID: UUID, expectedAnalysisID: UUID, day: TripRecallDay,
                                           includeTimeConflicts: Bool, covering interval: DateInterval?) throws -> FerryAnchorDiscovery {
        try database.execute("BEGIN DEFERRED")
        do {
            let workspace = try readOnlyPreviewWorkspace(tripID: tripID)
            guard !workspace.isHistorical, !workspace.isAnalysisStale, workspace.analysis?.id == expectedAnalysisID else {
                throw LibraryError.temporal(String(localized: "여행 자료가 바뀌었습니다. 현재 분석에서 다시 확인하세요."))
            }
            let points = try ferryDiscoveryPoints(in: workspace, day: day)
            let sources = try networkDatasets().filter { $0.includesTransportWays == true }
            guard sources.count <= 64 else { throw LibraryError.temporal(String(localized: "항로 자료가 많습니다. 자료를 직접 골라 시험하세요.")) }
            var previews: [FerryAnchorPreview] = []
            var checked = 0, unavailable = 0
            for source in sources {
                try Task.checkCancellation()
                do {
                    let prepared: RoadNetwork?
                    if includeTimeConflicts {
                        guard let subset = try ferryComparisonGraph(source: source, points: points, covering: interval) else { continue }
                        prepared = subset
                    } else {
                        let extent = try networkExtent(dataset: source)
                        guard points.lazy.filter({ extent.contains($0.coordinate) }).prefix(2).count == 2 else { continue }
                        prepared = nil
                    }
                    previews += try ferryAnchorPreviews(workspace: workspace, analysisID: expectedAnalysisID, day: day,
                        points: points, source: source, prepared: prepared, includeTimeConflicts: includeTimeConflicts, covering: interval)
                    checked += 1
                } catch is CancellationError { throw CancellationError() }
                catch { unavailable += 1 }
                guard previews.count <= 32 else {
                    throw LibraryError.temporal(String(localized: "확인할 페리 후보가 많습니다. 항로 자료를 직접 골라 시험하세요."))
                }
            }
            previews.sort {
                ($0.departure.timestamp, $0.arrival.timestamp, $0.source.id.uuidString) <
                    ($1.departure.timestamp, $1.arrival.timestamp, $1.source.id.uuidString)
            }
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return .init(previews: previews, checkedSourceCount: checked, unavailableSourceCount: unavailable)
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// Try an OSM file without adding either its bytes or a route to the archive.
    public func tryFerryFile(at url: URL, tripID: UUID, expectedAnalysisID: UUID,
                             days: [TripRecallDay]) throws -> (digest: String, previews: [FerryAnchorPreview]) {
        guard (1...2).contains(days.count) else { throw KnowledgeError.changed }
        let (trial, graph) = try readFerryFile(url)
        let workspace = try tripWorkspace(tripID: tripID)
        guard !workspace.isHistorical, !workspace.isAnalysisStale, workspace.analysis?.id == expectedAnalysisID else { throw KnowledgeError.changed }
        var previews = [FerryAnchorPreview]()
        for day in days {
            let points = try ferryDiscoveryPoints(in: workspace, day: day)
            previews += try ferryAnchorPreviews(workspace: workspace, analysisID: expectedAnalysisID, day: day,
                points: points, source: trial, prepared: graph)
        }
        return (trial.contentDigest, previews)
    }

    /// A manual file trial can stop partway along the mapped line. The full
    /// crossing need not exist in the archive, and this method never retains it.
    public func tryFerryBetweenAnchors(at url: URL, expectedDigest: String, tripID: UUID, expectedAnalysisID: UUID,
                                       departureID: UUID, arrivalID: UUID) throws -> FerryAnchorPreview {
        let (source, graph) = try readFerryFile(url)
        guard source.contentDigest == expectedDigest else { throw KnowledgeError.changed }
        let workspace = try tripWorkspace(tripID: tripID)
        guard workspace.analysis?.id == expectedAnalysisID else { throw KnowledgeError.changed }
        return try compareFerryAnchors(in: workspace, departureID: departureID, arrivalID: arrivalID, graph: graph, source: source)
    }

    func readFerryFile(_ url: URL) throws -> (NetworkDataset, RoadNetwork) {
        let access = ScopedAccess(url)
        defer { withExtendedLifetime(access) {} }
        let before = try FileFingerprint.read(url)
        guard (1...(64 * 1024 * 1024)).contains(before.bytes) else {
            throw LibraryError.temporal(String(localized: "64MiB 이하의 항로 OSM 파일을 선택하세요."))
        }
        let bytes = try Data(contentsOf: url)
        guard try FileFingerprint.read(url) == before else { throw KnowledgeError.changed }
        guard NetworkSourceDeclaration.parse(try OSMFileContents.declarationPrefix(bytes))?.format != "GTFS" else {
            throw LibraryError.temporal(String(localized: "GTFS 자료는 원래 제공자의 시간표와 형상으로 가져오세요."))
        }
        let graph = try OSMNetworkParser.parse(bytes, includeTransportWays: true)
        guard TransportNetworkRouter.hasEligibleWays(in: graph, mode: .ferry) else {
            throw LibraryError.temporal(String(localized: "이 파일에 비교할 수 있는 페리 항로가 없습니다."))
        }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let trial = NetworkDataset(id: UUID(), title: url.lastPathComponent, contentDigest: digest, importedAt: Date(),
            origin: .openStreetMap, attribution: "© OpenStreetMap contributors · ODbL",
            licenseURL: "https://www.openstreetmap.org/copyright", nodeCount: graph.nodes.count,
            wayCount: graph.ways.count, warnings: graph.warnings, includesTransportWays: true)
        return (trial, graph)
    }

    private func ferryDiscoveryPoints(in workspace: TripWorkspace, day: TripRecallDay) throws -> [TrackObservation] {
        let points = workspace.observations.filter { FerryAnchorDiscovery.includesAnchor($0, departingOn: day) }
        guard points.count <= 8_000 else {
            throw LibraryError.temporal(String(localized: "이날 위치 기록이 많습니다. 양쪽 위치 기록을 직접 고르세요."))
        }
        return points.contains(where: { day.contains($0.timestamp) }) ? points : []
    }

    // A camera repeating a dock coordinate can interrupt a different camera's
    // crossing. Group embedded fixes by source and recorded camera model only;
    // this is a comparison group, not a device identity or a clock correction.
    private func ferryPhotoStreams(_ points: [TrackObservation]) throws -> [[TrackObservation]] {
        let photos = points.filter { $0.origin == .photoGPS && $0.recallPhotoID != nil }
        guard photos.count >= 3 else { return [] }
        let ids = String(decoding: try JSONEncoder().encode(photos.compactMap { $0.recallPhotoID?.uuidString }), as: UTF8.self)
        let rows = try database.rows("SELECT payload FROM photos WHERE id IN (SELECT value FROM json_each(?))", [.text(ids)])
        let decoder = JSONDecoder()
        struct Group: Hashable { let source: UUID; let camera: String }
        var source = [UUID: Group]()
        for row in rows {
            try Task.checkCancellation()
            let photo = try decoder.decode(PhotoRecord.self, from: row)
            if let camera = photo.metadata.camera, !camera.isEmpty {
                source[photo.id] = Group(source: photo.sourceID, camera: camera)
            }
        }
        var groups = [Group: [TrackObservation]]()
        for p in photos { if let id = p.recallPhotoID, let key = source[id] { groups[key, default: []].append(p) } }
        return groups.values.filter { $0.count >= 3 && $0.count < points.count }
            .sorted { $0[0].id.uuidString < $1[0].id.uuidString }
    }

    func ferryAnchorPreviews(workspace: TripWorkspace, analysisID: UUID, day: TripRecallDay, points: [TrackObservation],
        source: NetworkDataset, prepared: RoadNetwork? = nil, includeTimeConflicts: Bool = false,
        covering interval: DateInterval? = nil) throws -> [FerryAnchorPreview] {
        guard points.count >= 2 else { return [] }
        let graph = try prepared ?? network(source: source)
        guard TransportNetworkRouter.hasEligibleWays(in: graph, mode: .ferry) else { return [] }
        let streams = try ferryPhotoStreams(points)
        let refs = FerryPassageReference.references(in: graph)
        let pairs = try FerryTerminalPairs.find(in: graph, observations: points, departureDay: day, streams: streams)
            .filter { pair in
                guard let interval else { return true }
                return FerryAnchorPreview.covers(interval, from: pair.departure.timestamp, to: pair.arrival.timestamp)
            }
        guard pairs.count <= 16 else {
            throw LibraryError.temporal(String(localized: "확인할 출발·도착 조합이 많습니다. 양쪽 위치 기록을 직접 고르세요."))
        }
        var previews: [FerryAnchorPreview] = [], verified: Set<UUID> = []
        for pair in pairs {
            try Task.checkCancellation()
            let anchors = [pair.departure, pair.arrival]
            try verifyRoutingTrackSupport(anchors.filter { $0.origin.isTrackEvidence }, verified: &verified)
            let result = try TransportNetworkRouter.evaluate(in: graph, mode: .ferry, points: anchors, maximumSnapDistance: 100)
            let candidate = FerryAnchorPreview(tripRevisionID: workspace.revision.id, analysisID: analysisID,
                departure: pair.departure, arrival: pair.arrival, interveningObservationCount: workspace.observations.count {
                    pair.departure.timestamp < $0.timestamp && $0.timestamp < pair.arrival.timestamp
                }, source: source, paths: result.paths, failure: nil, references: refs)
            let paths = try result.paths.filter { path in
                guard path.feasibleUnderProfile, Set(path.wayIDs).isSubset(of: pair.wayIDs),
                      (includeTimeConflicts || !candidate.conflictsWithPublishedDuration(path)) else { return false }
                if let stream = pair.stream {
                    return try candidate.compareIntermediate(streams[stream], path: path).interiorClose > 0
                }
                return true
            }
            guard !paths.isEmpty else { continue }
            previews.append(.init(tripRevisionID: workspace.revision.id, analysisID: analysisID,
                departure: pair.departure, arrival: pair.arrival, interveningObservationCount: workspace.observations.count {
                    pair.departure.timestamp < $0.timestamp && $0.timestamp < pair.arrival.timestamp
                }, source: source, paths: paths, failure: nil, references: refs))
        }
        return previews
    }
}
