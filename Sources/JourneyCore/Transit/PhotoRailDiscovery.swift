import Foundation

public enum PhotoRailInput: Hashable, Sendable {
    case folder(URL)
    case retained(UUID)
}

public struct PhotoRailDiscovery: Sendable {
    public struct Match: Identifiable, Sendable {
        public struct ID: Hashable, Sendable {
            public let movement: UUID
            public let digest: String
        }
        public let id: ID
        public let input: PhotoRailInput
        public let start, end: Date
        public let from, to, source, zone: String
        public let corridor: PhotoRailCorridor?
        public let optionCount: Int
        public let hasOtherStations: Bool
    }
    public struct StationVicinity: Identifiable, Sendable {
        public let id: Match.ID
        public let name, source, stationID: String
        public let photoCount: Int
        public let farthestMeters: Double
        public let context: RecallPhotoEpisodeContext
    }
    public internal(set) var stationVicinities: [StationVicinity] = []
    public let considered: Int
    public internal(set) var nearStationPairCount = 0
    public internal(set) var matches: [Match] = []
    public internal(set) var outsidePeriods: [String] = []
    public internal(set) var stationPhotoComparisons: [RailStationPhotoComparison] = []
    public internal(set) var sourceCount = 0
    public internal(set) var scheduleConflicts: [PhotoRailScheduleConflict] = []
    public internal(set) var issues: [String] = []
}

extension LibrarySession {
    /// Search the selected map days; nil source searches all retained feeds.
    /// A completed search does not import files, review candidates, or change routes.
    public func discoverPhotoRail(tripID: UUID, revisionID: UUID, analysisID: UUID,
        intervals: [DateInterval], input: PhotoRailInput? = nil, movementID: UUID? = nil, referenceFolders: [URL] = [], comparingCorridors: Bool = false,
        excluding changed: Set<UUID> = []) throws -> PhotoRailDiscovery {
        try database.execute("BEGIN DEFERRED")
        do {
            let result = try readPhotoRail(tripID: tripID, revisionID: revisionID, analysisID: analysisID, intervals: intervals,
                input: input, movementID: movementID, referenceFolders: referenceFolders, comparingCorridors: comparingCorridors, changed: changed)
            try database.execute("COMMIT")
            return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    private func readPhotoRail(tripID: UUID, revisionID: UUID, analysisID: UUID, intervals: [DateInterval],
        input: PhotoRailInput?, movementID: UUID?, referenceFolders: [URL], comparingCorridors: Bool, changed: Set<UUID>) throws -> PhotoRailDiscovery {
        let retained = try transitDatasets()
        if input == nil && retained.isEmpty && referenceFolders.isEmpty { return .init(considered: 0) }
        let workspace = try readOnlyPreviewWorkspace(tripID: tripID)
        guard !workspace.isHistorical, !workspace.isAnalysisStale, workspace.revision.id == revisionID,
              let analysis = workspace.analysis, analysis.id == analysisID else {
            throw LibraryError.temporal(String(localized: "현재 여행에서 날짜를 다시 선택하세요."))
        }
        let modes = try acceptedRecallMovementModes(workspace: workspace)
        var locked = Set(try activeRecallRoutePartitions(workspace: workspace).map(\.movementID))
            .union(try activeRecallPinnedRoutes(workspace: workspace).map(\.movementID))
        if comparingCorridors {
            let reviewed = try transitRouteSnapshot()
            locked.formUnion(reviewed.proposals.compactMap { proposal in
                guard proposal.tripID == tripID, proposal.analysisID == analysisID,
                      reviewed.review(for: proposal.id) != nil else { return nil }
                return proposal.photoWindowMovementID
            })
            let roads = try routingSnapshot()
            locked.formUnion(roads.proposals.filter { $0.tripID == tripID && $0.analysisID == analysisID &&
                roads.review(for: $0.id)?.pathID != nil }.map(\.movementID))
        }
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let eligible = analysis.movements.filter { m in
            guard movementID == nil || movementID == m.id else { return false }
            let duration = m.end.timeIntervalSince(m.start)
            return (2...2000).contains(m.pointIDs.count) && duration > 0 && duration <= 21600 &&
                intervals.contains { m.start < $0.end && m.end > $0.start } && !locked.contains(m.id) &&
                (modes[m.id].map { $0 == .rail } ?? true)
        }
        let constraints = try PhotoTrackRouteConstraints(observations: workspace.observations)
        let sources = input.map { [$0] } ?? (retained.map { .retained($0.id) } + referenceFolders.map { .folder($0) })
        var result = PhotoRailDiscovery(considered: eligible.count)
        var verified = Set<UUID>()
        var nearStationPairs = Set<UUID>()
        var seen = Set<String>()
        for source in sources {
            try Task.checkCancellation()
            var title = String(localized: "보관 시간표")
            do {
                let feed: GTFSFeed, digest: String
                switch source {
                case .retained(let id):
                    guard let dataset = retained.first(where: { $0.id == id }) else { throw LibraryError.temporal(String(localized: "시간표를 찾을 수 없습니다.")) }
                    title = dataset.title; digest = dataset.contentDigest; feed = try transitFeed(datasetID: id)
                case .folder(let url):
                    title = url.lastPathComponent
                    let access = ScopedAccess(url)
                    defer { withExtendedLifetime(access) {} }
                    let read = try Self.readTransitFolder(url)
                    feed = read.1; digest = try Self.transitBundle(read.0).digest
                }
                guard seen.insert(digest).inserted else { continue }
                let stations = try PhotoRailStations(feed)
                result.sourceCount += 1
                let outside = try feed.outsidePublishedRailPeriod(intervals, latestClock: stations.maxClock)
                if let period = outside {
                    result.outsidePeriods.append(title + " · " + period)
                    // Station locations may help inspect a selected day's photographs.
                    // Never search a mismatched schedule for services, even on the same weekday.
                    guard comparingCorridors || (intervals.count == 1 && intervals[0].duration <= 48 * 3600) else { continue }
                }
                var conflicts = 0
                for movement in eligible {
                    try Task.checkCancellation()
                    let base = movement.pointIDs.compactMap { byID[$0] }.sorted { ($0.timestamp, $0.id.uuidString) < ($1.timestamp, $1.id.uuidString) }
                    guard base.count == movement.pointIDs.count, Set(movement.pointIDs).count == base.count else { conflicts += 1; continue }
                    guard let first = base.first, let last = base.last else { continue }
                    let points: [TrackObservation]
                    do { points = try constrainedPhotoRailPoints(base, constraints: constraints, verified: &verified) }
                    catch is CancellationError { throw CancellationError() }
                    catch { conflicts += 1; continue }
                    if comparingCorridors && points.contains(where: { p in
                        p.recallPhotoID.map(changed.contains) == true || !(p.origin == .photoGPS || p.origin.isTrackEvidence)
                    }) { continue }
                    func collectVicinity() throws {
                        guard (comparingCorridors || movementID == movement.id), intervals.contains(where: { $0.start <= first.timestamp && last.timestamp <= $0.end }),
                              let station = try stations.commonStation(points) else { return }
                        let id = try PhotoEvidenceIdentifier.make("station-vicinity-v1:\(digest):\(movement.id)")
                        let context = RecallPhotoEpisodeContext(id: id, sourceID: first.sourceID, reviewID: nil, basis: .stationVicinity,
                            title: String(localized: "\(String(describing: station.name)) 주변"), start: first.timestamp, end: last.timestamp, coordinate: station.coordinate,
                            radiusMeters: 300, mode: .unknown, sourcePath: title, memberPhotoIDs: Set(points.compactMap(\.recallPhotoID)))
                        try context.validate()
                        result.stationVicinities.append(.init(id: .init(movement: movement.id, digest: digest),
                            name: station.name, source: title, stationID: station.stationID, photoCount: station.count, farthestMeters: station.distance, context: context))
                    }
                    guard let bounds = stations.observedWindow(points) else { try collectVicinity(); continue }
                    func collectComparison() {
                        guard intervals.count == 1, intervals[0].duration <= 48 * 3600 else { return }
                        if let pair = RailStationPhotoComparison.find(points: points, stations: stations, bounds: bounds,
                            intervals: intervals, movement: movement.id, digest: digest, source: title, zone: feed.timeZoneID, outsidePeriod: outside != nil) {
                            result.stationPhotoComparisons.append(pair)
                        }
                    }
                    if outside != nil { collectComparison(); try collectVicinity(); continue }
                    nearStationPairs.insert(movement.id)
                    let window = try PhotoRailWindow.search(feed: feed, points: points, source: title, stations: stations, intervals: intervals)
                    // Only offer a run that lands on one of the included days.
                    if let conflict = window.scheduleConflict, result.scheduleConflicts.count < 8 {
                        result.scheduleConflicts.append(conflict)
                    }
                    let options = window.candidates
                    guard let representative = options.first else { collectComparison(); try collectVicinity(); continue }
                    result.matches.append(.init(id: .init(movement: movement.id, digest: digest), input: source,
                        start: first.timestamp, end: last.timestamp, from: representative.from, to: representative.to,
                        source: title, zone: feed.timeZoneID, corridor: comparingCorridors && window.directSetComplete ? PhotoRailCorridor.compare(options) : nil, optionCount: options.count,
                        hasOtherStations: options.contains { $0.leg.fromStopID != representative.leg.fromStopID || $0.lastLeg.toStopID != representative.lastLeg.toStopID }))
                }
                if conflicts > 0 { result.issues.append(String(localized: "\(String(describing: title)): 위치 기록을 확인할 수 없는 구간 \(String(describing: conflicts))개를 제외했습니다.")) }
            } catch is CancellationError { throw CancellationError() }
            catch { result.issues.append("\(title): \(error.localizedDescription)") }
        }
        result.nearStationPairCount = nearStationPairs.count
        result.stationPhotoComparisons.sort { ($0.first.time,$0.last.time,$0.id.movement.uuidString,$0.id.digest) <
            ($1.first.time,$1.last.time,$1.id.movement.uuidString,$1.id.digest) }
        result.matches.sort { ($0.start,$0.source,$0.id.movement.uuidString,$0.id.digest) < ($1.start,$1.source,$1.id.movement.uuidString,$1.id.digest) }
        return result
    }
}
