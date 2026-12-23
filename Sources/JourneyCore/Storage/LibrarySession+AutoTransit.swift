import Foundation
import Crypto

/// A train ride inferred from the photos at either end: both lie by a railway, the line between
/// them fits the time, and nothing in the photos says it was a car. It is drawn as an inferred
/// line and never replaces a route the owner saved.
public struct RecallRailLine: Codable, Identifiable, Equatable, Sendable {
    public enum Basis: String, Codable, Sendable {
        /// Both photos were taken within a few hundred metres of a railway.
        case nearRailway
        /// The photos show a train or a station.
        case photoScene
        /// The owner saved this hop as a train.
        case owner
    }
    public let id: UUID
    public let tripID: UUID
    public let analysisID: UUID
    public let movementID: UUID
    public let start: Date
    public let end: Date
    public internal(set) var geometry: [GeoCoordinate]
    public let datasetID: UUID
    public let basis: Basis
    /// The line, boarding and alighting stations the offline place store names for the ride; its
    /// `geometry` is then that line's track between the two stations.
    public internal(set) var line: TransitLineLabel? = nil
}

/// What fetching a trip's missing OpenStreetMap areas would take (`LibrarySession.openStreetMapFetchEstimate`).
public struct OpenStreetMapFetchEstimate: Equatable, Sendable {
    static let bytesPerNode = 110.0
    static let secondsPerArea = 35.0
    /// The server sends a large answer at about a megabyte a second.
    static let bytesPerSecond = 1_000_000.0
    /// Areas of every street and path (asked for first: they place walks most exactly), of railways and
    /// main roads, and of ferry crossings, still to come from the public server.
    public let streets: Int, main: Int, ferries: Int
    /// Areas taken without the public server: those the offline road store holds (nothing is sent anywhere
    /// for them) and those the hosted road pack holds (its chunks are fetched without asking).
    public var local = 0
    /// The public server's part only: the store answers at once.
    public let bytes: Int
    public let seconds: Double
    public var areas: Int { networkAreas + local }
    public var networkAreas: Int { streets + main + ferries }

    /// 지도 받기's question (the 받기 sends to the public server): "지도 17곳을 공개 서버에서 받을까요?"
    public var questionTitle: String {
        String(localized: "지도 \(String(describing: networkAreas))곳을 공개 서버에서 받을까요?")
    }
    public var megabytes: Int { max(1, Int((Double(bytes) / 1_000_000).rounded())) }
    public var minutes: Int { max(1, Int((seconds / 60).rounded(.up))) }
    /// "거리 12곳 · 철도·주요 도로 5곳 · 페리 2곳 · 약 48 MB · 약 4분" and what is sent.
    public var questionMessage: String {
        var kinds: [String] = []
        if streets > 0 { kinds.append(String(localized: "거리 \(String(describing: streets))곳")) }
        if main > 0 { kinds.append(String(localized: "철도·주요 도로 \(String(describing: main))곳")) }
        if ferries > 0 { kinds.append(String(localized: "페리 \(String(describing: ferries))곳")) }
        return kinds.joined(separator: " · ") + " · " + String(localized: "약 \(String(describing: megabytes)) MB · 약 \(String(describing: minutes))분\n걷기 경로를 정확히 맞추는 거리 지도부터 받습니다. 받은 지도는 보관함에 남아 다시 받지 않습니다. 경로 주변 지역의 범위만 OpenStreetMap 서버에 보냅니다.")
    }
}

/// What one run of `fetchOpenStreetMapAreas` did, counted in places as the estimate counts them.
public struct OpenStreetMapFetchResult: Equatable, Sendable {
    /// Areas kept as datasets.
    public var added = 0
    /// Areas the public server was asked for and did not answer: asked for again on a later run.
    public var failed = 0
    /// Of those answered, how many the offline road store answered.
    public var local = 0
    /// Areas not asked for: neither the store nor the hosted pack gave them and the public server is not to be asked.
    public var skipped = 0
    /// Of those answered, how many the hosted road pack answered.
    public var hosted = 0
    public init(added: Int = 0, failed: Int = 0, local: Int = 0, skipped: Int = 0, hosted: Int = 0) {
        self.added = added; self.failed = failed; self.local = local; self.skipped = skipped; self.hosted = hosted
    }
}

/// The public server's slots for one run of `fetchOpenStreetMapAreas`: it gives each client a couple and
/// answers busy beyond them, so no more than two queries of a run are with it at a time. An area the store
/// or the hosted pack holds is started alongside as many others as there are workers; when the pack cannot
/// give it and it goes on to the public server, it waits here for its turn like every other area. Once the
/// server could not be reached at all, the areas still waiting fail the same way without being sent.
actor PublicServerSlots {
    private var free = 2
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var unreachable: Error?

    func ask(_ query: @Sendable () async throws -> Data) async throws -> Data {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
        // The slot passes straight to whoever waited longest.
        defer { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
        try Task.checkCancellation()
        if let unreachable { throw unreachable }
        do { return try await query() }
        catch let error where OpenStreetMapAreas.isUnreachable(error) { unreachable = error; throw error }
    }
}

/// The road store one run of `fetchOpenStreetMapAreas` reads; once it stops answering, the rest of the run goes without it.
/// And the hosted pack the run fetches from, which looks after its own failures (`HostedRoadPackClient.backOff`),
/// and the public server's slots for the run.
final class OfflineRoadStoreInUse: @unchecked Sendable {
    private let lock = NSLock()
    private var store: OfflineRoadStore?
    let pack: HostedRoadPackClient?
    let publicServer = PublicServerSlots()
    init(_ source: OpenStreetMapAreaSource) { store = source.store; pack = source.pack }
    var current: OfflineRoadStore? { lock.withLock { store } }
    func drop() { lock.withLock { store = nil } }
    /// `OpenStreetMapAreaSource.covers`, of the store still in use.
    func covers(_ area: OpenStreetMapAreas.Area) -> Bool { OpenStreetMapAreaSource.covers(area, store: current, pack: pack) }
}

/// Who gave an area's document.
enum OpenStreetMapAreaOrigin: Sendable { case store, pack, publicServer }

/// A rectangle OpenStreetMap already answered for. What it returned is kept as a dataset (or it had
/// nothing to return), so the same ground is not asked for again on a later calculation.
struct OpenStreetMapAreaRequest: Codable, Equatable, Sendable {
    let south: Double, west: Double, north: Double, east: Double
    let allStreets: Bool
    /// The dataset that keeps what the answer returned; nil when it held no road or railway.
    /// Removing that dataset forgets the answer, so the area can be asked for again.
    let datasetID: UUID?
    let answeredAt: Date
    /// Asked for ferry crossings only (absent in requests kept before there were such areas).
    var ferries: Bool? = nil
    var box: OpenStreetMapAreas.Box { .init(south: south, west: west, north: north, east: east) }
}

extension LibrarySession {
    func openStreetMapAreaRequests() throws -> [OpenStreetMapAreaRequest] {
        try database.entities("osmAreaRequest", as: OpenStreetMapAreaRequest.self)
    }

    func rememberOpenStreetMapArea(_ area: OpenStreetMapAreas.Area, datasetID: UUID?) throws {
        let request = OpenStreetMapAreaRequest(south: area.box.south, west: area.box.west, north: area.box.north,
            east: area.box.east, allStreets: area.allStreets, datasetID: datasetID, answeredAt: Date(), ferries: area.ferries ? true : nil)
        try database.insert(request, id: UUID(), kind: "osmAreaRequest")
    }

    static let autoStreetsTitle = "OSM 자동 · 거리"
    static let autoMainTitle = "OSM 자동 · 철도·주요 도로"
    static let autoFerriesTitle = "OSM 자동 · 페리"
    static func autoTitle(_ area: OpenStreetMapAreas.Area) -> String {
        area.ferries ? autoFerriesTitle : area.allStreets ? autoStreetsTitle : autoMainTitle
    }

    /// Fetches the OpenStreetMap areas a trip still lacks and keeps each as a retained dataset.
    /// Returns how many areas were added, how many could not be fetched, how many of them the offline
    /// road store and the hosted pack answered, and how many were not asked for at all. An area the store
    /// holds is taken from it at once; one the hosted pack holds is fetched from it without asking; any
    /// other area, or one the pack could not give now, is asked of the public server only when `source`
    /// allows it, and is otherwise passed over (`skipped`), not counted as a failure: its hops are drawn
    /// as unconfirmed lines, and nothing is remembered of it, so the next run asks again.
    /// `day` or `photoIDs` keep only the areas around that day's moves or the moves into and out of those photos.
    /// Two areas are asked of the public server at a time, however many the store and the pack answer
    /// alongside (it gives each client a couple of slots and answers busy beyond them, which
    /// `OpenStreetMapAreas.fetch` waits out), and each answer is kept while the next is fetched. Ferry
    /// areas near one another are asked for in one query and kept as one dataset; each of them is
    /// remembered as answered by it.
    /// `movements` keeps only the areas around those moves.
    public func fetchOpenStreetMapAreas(tripID: UUID, restrictingTo day: TripRecallDay? = nil, usingPhotos photoIDs: Set<UUID> = [],
                                        movements: Set<UUID>? = nil, source: OpenStreetMapAreaSource = .publicOnly,
                                        progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> OpenStreetMapFetchResult {
        guard let places = try openStreetMapAreasToFetch(tripID: tripID, restrictingTo: day, usingPhotos: photoIDs, movements: movements)
        else { return .init() }
        return try await fetchOpenStreetMapAreas(places, source: source, progress: progress)
    }

    func fetchOpenStreetMapAreas(_ places: [OpenStreetMapAreas.Area], source: OpenStreetMapAreaSource,
                                 progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> OpenStreetMapFetchResult {
        let asked = OpenStreetMapAreas.ferryBatches(places)
        let store = OfflineRoadStoreInUse(source)
        var added = 0, failed = 0, local = 0, skipped = 0, hosted = 0, done = 0, unreachable = false, total = asked.count
        let workers = routingWorkers
        // The areas the store lacks, all at once: the pack's directory (the first time), then every chunk
        // they read, so chunks that lie together in a file come in one request whichever area wants them.
        // With a store that holds every area nothing is asked of the pack's host.
        if let pack = source.pack {
            let lacking = asked.filter { source.store?.covers($0) != true }
            if !lacking.isEmpty { try await pack.prepare(lacking) }
        }
        try await withThrowingTaskGroup(of: (Int, Result<(data: Data, origin: OpenStreetMapAreaOrigin, graph: RoadNetwork?), Error>).self) { group in
            // The most exact first: every street (walks fit their paths), then railways and main roads, then ferries.
            func rank(_ area: OpenStreetMapAreas.Area) -> Int { area.ferries ? 2 : area.allStreets ? 0 : 1 }
            var next = 0, areas = asked.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
            /// Answers come back in any order; each is kept as an area in the order of `areas`, so the
            /// datasets' import times and rows (which later decide the order areas are routed in) are
            /// the same from one run to the next. An area passed over holds its place.
            enum Answer { case passed, got(Result<(data: Data, origin: OpenStreetMapAreaOrigin, graph: RoadNetwork?), Error>) }
            var answered: [Int: Answer] = [:], kept = 0, inFlight = 0, reported = false
            while true {
                var changed = true
                while changed {
                    changed = false
                    // Two areas are fetched from the server at a time; an area the store or the hosted pack holds is
                    // read and parsed alongside as many others as there are workers (the pack's chunks are kept on
                    // this Mac by now; one the pack cannot give after all waits for one of the server's two slots,
                    // `PublicServerSlots`). No more than a few answers wait for a slower earlier one. Without the server,
                    // only an area the store or the pack holds is started; an area passed over because the server
                    // could not be reached, or because the owner turned it off, holds its place.
                    while next < areas.count, next - kept < max(8, 2 * workers),
                          inFlight < (store.covers(areas[next]) ? max(2, workers) : 2) {
                        let index = next, area = areas[index]; next += 1; changed = true
                        if !store.covers(area) {
                            if !source.allowsPublicServer { skipped += area.members.count; answered[index] = .passed; continue }
                            if unreachable { failed += area.members.count; answered[index] = .passed; continue }
                        }
                        inFlight += 1
                        group.addTask {
                            do {
                                let answer = try await Self.answer(area, source: source, store: store)
                                // Parsed here, from the bytes the import keeps: the same graph the import parses.
                                let graph = OpenStreetMapAreas.hasWays(answer.data) ? try? OSMNetworkParser.parse(answer.data, includeTransportWays: true) : nil
                                try Task.checkCancellation()
                                return (index, .success((answer.data, answer.origin, graph)))
                            }
                            catch is CancellationError { throw CancellationError() }
                            catch { return (index, .failure(error)) }
                        }
                    }
                    if !reported { reported = true; progress?(0, areas.count) }
                    // The areas answered so far are kept in their order, up to the first still being fetched.
                    while let answer = answered.removeValue(forKey: kept) {
                        let area = areas[kept]; kept += 1; changed = true
                        guard case .got(let result) = answer else { continue }
                        do {
                            let (data, origin, graph) = try result.get()
                            if OpenStreetMapAreas.hasWays(data) {
                                let folder = FileManager.default.temporaryDirectory.appending(path: "journey-osm-\(UUID().uuidString)")
                                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                                defer { try? FileManager.default.removeItem(at: folder) }
                                let file = folder.appending(path: "\(Self.autoTitle(area)) · \(area.box.overpass).osm")
                                try data.write(to: file)
                                let dataset = try importNetwork(at: file, origin: .openStreetMap, includeTransportWays: true, parsed: graph)
                                for member in area.members { try rememberOpenStreetMapArea(member, datasetID: dataset.id) }
                                // Counted as places, as the estimate counts them: a batch of crossings is several.
                                added += area.members.count
                            } else {
                                // The server answered: nothing is mapped there. Remembered, not counted as a failure.
                                for member in area.members { try rememberOpenStreetMapArea(member, datasetID: nil) }
                            }
                            if origin == .store { local += area.members.count } else if origin == .pack { hosted += area.members.count }
                        } catch is CancellationError { throw CancellationError() }
                        catch OpenStreetMapAreas.TooLarge.tooLarge where area.parts.count > 1 {
                            // A batch too much for one query: its areas asked for one by one, after those already queued.
                            areas += area.members
                            total = areas.count
                        } catch OpenStreetMapAreas.TooLarge.tooLarge where OpenStreetMapAreas.quarters(area.box) != nil {
                            // Asked for again in quarters, after the areas already queued.
                            areas += OpenStreetMapAreas.quarters(area.box)!.map {
                                var quarter = OpenStreetMapAreas.Area(box: $0, allStreets: area.allStreets); quarter.ferries = area.ferries; return quarter
                            }
                            total = areas.count
                        } catch is OpenStreetMapAreaSource.NotAsked {
                            // The store stopped answering, or the pack could not give the area now, and the server
                            // is not to be asked: left as the owner chose, and asked for again on the next run.
                            skipped += area.members.count
                        } catch let error where OpenStreetMapAreas.isUnreachable(error) {
                            // No way to the server: every area not yet asked for would fail the same way.
                            unreachable = true; failed += area.members.count
                        } catch { failed += area.members.count }
                        done += 1
                        progress?(done, areas.count)
                    }
                }
                guard let (index, result) = try await group.next() else { break }
                try Task.checkCancellation()
                inFlight -= 1
                answered[index] = .got(result)
            }
        }
        progress?(total, total)
        // The pack's kept chunks go back to their cap once the run has read them, never while it reads.
        source.pack?.prune()
        return .init(added: added, failed: failed, local: local, skipped: skipped, hosted: hosted)
    }

    /// One area's document: from the store when it holds the area, else from the hosted pack when that
    /// holds it, else from the public server when allowed.
    /// A store that stops answering (its drive unplugged) is left for the rest of the run. A pack that
    /// cannot give the area now (its host out of reach or answering wrongly, a chunk that does not check)
    /// gives nothing of it: the area goes on to the public server when that is allowed and is otherwise
    /// not asked for, exactly as with no pack. Only a whole document ever comes back from either.
    static func answer(_ area: OpenStreetMapAreas.Area, source: OpenStreetMapAreaSource,
                       store: OfflineRoadStoreInUse) async throws -> (data: Data, origin: OpenStreetMapAreaOrigin) {
        if let current = store.current, current.covers(area) {
            do { return (try current.osmXML(for: area, limits: source.limits), .store) }
            catch is OfflineRoadStore.Unavailable { store.drop() }
        }
        if let pack = store.pack, pack.covers(area) {
            do { return (try await pack.document(for: area, limits: source.limits), .pack) }
            catch is CancellationError { throw CancellationError() }
            // Too much for one document: asked for in quarters, as from the store.
            catch OpenStreetMapAreas.TooLarge.tooLarge { throw OpenStreetMapAreas.TooLarge.tooLarge }
            catch {}
        }
        guard source.allowsPublicServer else { throw OpenStreetMapAreaSource.NotAsked() }
        return (try await store.publicServer.ask { try await source.fetch(area) }, .publicServer)
    }

    /// What fetching the map areas a trip still lacks would take: how many areas of each kind, about how
    /// much data and about how long. Areas the offline map or the hosted pack holds are counted apart
    /// (`local`): the pack's directory is taken first when the store lacks an area, so they are known.
    /// Sizes follow the areas of each kind already kept (an OpenStreetMap
    /// way-and-node document holds about 110 bytes a node); times follow the public server, which takes
    /// about half a minute a query, answers two at a time and sends about a megabyte a second. Ferry areas
    /// near one another share one query (`OpenStreetMapAreas.ferryBatches`). Nil without a current analysis. Reads only.
    public func openStreetMapFetchEstimate(tripID: UUID, source: OpenStreetMapAreaSource = .publicOnly) async throws -> OpenStreetMapFetchEstimate? {
        guard let areas = try openStreetMapAreasToFetch(tripID: tripID) else { return nil }
        if let pack = source.pack, areas.contains(where: { source.store?.covers($0) != true }) { await pack.open() }
        return try openStreetMapFetchEstimate(areas, source: source)
    }

    /// The estimate for these areas: those the store or the hosted pack holds are counted apart and cost
    /// nothing of the public server.
    func openStreetMapFetchEstimate(_ all: [OpenStreetMapAreas.Area], source: OpenStreetMapAreaSource) throws -> OpenStreetMapFetchEstimate {
        let areas = all.filter { !source.covers($0) }
        var density: [String: (nodes: Double, degrees: Double)] = [:]
        for set in try networkDatasets() {
            for title in [Self.autoStreetsTitle, Self.autoMainTitle, Self.autoFerriesTitle] where set.title.hasPrefix(title) {
                guard let box = OpenStreetMapAreas.Box(fileTitle: set.title), box.height * box.width > 0 else { continue }
                density[title, default: (0, 0)].nodes += Double(set.nodeCount)
                density[title, default: (0, 0)].degrees += box.height * box.width
            }
        }
        // Without areas of the kind kept yet: a city's streets, a region's main roads, a few crossings.
        let fallback = [Self.autoStreetsTitle: 2_000_000.0, Self.autoMainTitle: 150_000.0, Self.autoFerriesTitle: 2_000.0]
        let bytes = areas.reduce(0.0) { total, area in
            let title = Self.autoTitle(area)
            let perDegree = density[title].flatMap { $0.degrees > 0 ? $0.nodes / $0.degrees : nil } ?? fallback[title] ?? 0
            return total + perDegree * area.box.height * area.box.width * OpenStreetMapFetchEstimate.bytesPerNode
        }
        return OpenStreetMapFetchEstimate(streets: areas.filter(\.allStreets).count, main: areas.filter { !$0.allStreets && !$0.ferries }.count,
            ferries: areas.filter(\.ferries).count, local: all.count - areas.count, bytes: Int(bytes),
            seconds: (Double(OpenStreetMapAreas.ferryBatches(areas).count) / 2).rounded(.up) * OpenStreetMapFetchEstimate.secondsPerArea
                + bytes / OpenStreetMapFetchEstimate.bytesPerSecond)
    }

    /// The areas a trip's current analysis still lacks; nil without a current analysis. Reads only.
    /// With `day` or `photoIDs`, only the areas that reach the ground of that day's moves, or of the moves
    /// into and out of those photos: a recalculation of one of them does not wait on the whole trip's areas.
    func openStreetMapAreasToFetch(tripID: UUID, restrictingTo day: TripRecallDay? = nil,
                                   usingPhotos photoIDs: Set<UUID> = [], movements: Set<UUID>? = nil) throws -> [OpenStreetMapAreas.Area]? {
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale else { return nil }
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let scoped: Set<UUID>? = !photoIDs.isEmpty ? photoIDs.reduce(into: []) { scope, id in
            scope.formUnion(PhotoRouteUsage(photoID: id, in: workspace).intervals.map(\.id))
        } : movements ?? day.map { day in Set(analysis.movements.filter { day.overlaps(start: $0.start, end: $0.end) }.map(\.id)) }
        if let scoped {
            let grounds = analysis.movements.filter { scoped.contains($0.id) }.compactMap { movement -> OpenStreetMapAreas.Box? in
                let points = movement.pointIDs.compactMap { byID[$0]?.coordinate }
                guard let first = points.first else { return nil }
                return points.dropFirst().reduce(OpenStreetMapAreas.Box(first, first, padMeters: 0)) { $0.union(.init($1, $1, padMeters: 0)) }
            }
            guard !grounds.isEmpty else { return [] }
            return try openStreetMapAreasToFetch(workspace: workspace, analysis: analysis, byID: byID)
                .filter { area in grounds.contains(where: area.box.intersects) }
        }
        return try openStreetMapAreasToFetch(workspace: workspace, analysis: analysis, byID: byID)
    }

    private func openStreetMapAreasToFetch(workspace: TripWorkspace, analysis: TripAnalysis,
                                           byID: [UUID: TrackObservation]) throws -> [OpenStreetMapAreas.Area] {
        var hops: [OpenStreetMapAreas.Hop] = []
        for movement in analysis.movements {
            let points = movement.pointIDs.compactMap { byID[$0] }.sorted { $0.timestamp < $1.timestamp }
            for (a, b) in zip(points, points.dropFirst()) {
                hops.append(.init(from: a.coordinate, to: b.coordinate, seconds: b.timestamp.timeIntervalSince(a.timestamp)))
            }
        }
        hops += try ownerRoadHops(workspace: workspace, analysis: analysis, byID: byID)
        // Where a stale or wrong position is left out, the travel runs between the firm positions either
        // side of it, across movements: a hop to or from the wrong one is impossible and asks for nothing.
        let parameters = RouteFirstParameters()
        let owners = try routeFirstInputs(workspace: workspace, analysis: analysis, parameters: parameters).owners
        hops += Self.firmHopsAcrossWeakPositions(workspace.observations, owners: owners, parameters: parameters)
        let datasets = try networkDatasets()
        let requests = try openStreetMapAreaRequests().filter { $0.datasetID.map(Set(datasets.map(\.id)).contains) ?? true }
        let covered = openStreetMapAreaCoverage(datasets: datasets, requests: requests)
        // Ferry crossings around the legs that may be on the water, asked for once per place. A dataset
        // that answered a batch is named for the batch's union box but holds only its members' areas, which
        // are remembered each: its title box counts only for a dataset no remembered area points to.
        let remembered = Set(requests.compactMap(\.datasetID))
        let ferried = requests.filter { $0.ferries == true }.map(\.box) + datasets.compactMap { dataset in
            dataset.title.hasPrefix(Self.autoFerriesTitle) && !remembered.contains(dataset.id) ? OpenStreetMapAreas.Box(fileTitle: dataset.title) : nil
        }
        let ferries = workspace.unusedModes.contains(.ferry) ? [] : OpenStreetMapAreas.ferryAreas(for: try waterLegs(workspace: workspace)) { from, to in
            ferried.contains { $0.contains(from) && $0.contains(to) }
        }
        return OpenStreetMapAreas.areas(for: hops, alreadyCovered: covered) + ferries
    }

    /// Whether the library already holds what a rectangle asks for, by the two corners given: a file the
    /// owner imported whose extent holds both (with railways, for rail and main roads), or one rectangle
    /// already answered (`OpenStreetMapAreas.answered`). Reads only.
    func openStreetMapAreaCoverage(datasets: [NetworkDataset], requests: [OpenStreetMapAreaRequest])
        -> (GeoCoordinate, GeoCoordinate, _ allStreets: Bool) -> Bool {
        // An automatic area covers the rectangle it was asked for, named in its title, not the extent of
        // what came back: a road that crosses the rectangle comes whole, far beyond it, without the roads
        // beside it out there. Files the owner imported cover the extent of their data.
        let automatic = datasets.compactMap { dataset -> (box: OpenStreetMapAreas.Box, allStreets: Bool)? in
            let streets = dataset.title.hasPrefix(Self.autoStreetsTitle)
            guard streets || dataset.title.hasPrefix(Self.autoMainTitle), let box = OpenStreetMapAreas.Box(fileTitle: dataset.title) else { return nil }
            return (box, streets)
        }
        let imported = datasets.filter {
            !$0.title.hasPrefix(Self.autoStreetsTitle) && !$0.title.hasPrefix(Self.autoMainTitle) && !$0.title.hasPrefix(Self.autoFerriesTitle)
        }
        let rail = imported.filter { $0.includesTransportWays == true }.compactMap(\.coverageExtentV1)
        let streets = imported.compactMap(\.coverageExtentV1)
        // A rectangle already answered is not asked for again: the roads it returned may stop short
        // of a photo at its edge, and an area with no road or railway returns nothing every time.
        // An answer whose data is no longer kept does not count.
        let answered = OpenStreetMapAreas.withSplitAreas(requests.filter { $0.ferries != true }.map { ($0.box, $0.allStreets) } + automatic)
        return { from, to, allStreets in
            (allStreets ? streets : rail).contains { $0.contains(from, marginMeters: 50) && $0.contains(to, marginMeters: 50) }
                || OpenStreetMapAreas.answered(answered, from: from, to: to, allStreets: allStreets)
        }
    }

    /// The hops whose road `proposeOwnerRoad` looks for at any pace: a move the owner gave a walk, drive
    /// or ride that the road plan leaves out is joined by its two ends alone, however fast that is, so
    /// its areas are asked for between those ends. Every other hop is asked for at a ground pace only.
    func ownerRoadHops(workspace: TripWorkspace, analysis: TripAnalysis, byID: [UUID: TrackObservation]) throws -> [OpenStreetMapAreas.Hop] {
        let owned = try acceptedRecallMovementModes(workspace: workspace).compactMapValues(\.recallRoadMode)
        guard !owned.isEmpty else { return [] }
        let skipped = Dictionary(try recallRoadRoutingPlan(workspace: workspace).skipped.map { ($0.movementID, $0.reason) },
            uniquingKeysWith: { first, _ in first })
        return analysis.movements.compactMap { movement in
            guard owned[movement.id] != nil, let skip = skipped[movement.id] else { return nil }
            let points = movement.pointIDs.compactMap { byID[$0] }
            guard RecallOnlineRoadPlan.acceptsForcedMode(points: points, pointCount: movement.pointIDs.count, skip: skip),
                  let ends = RecallOnlineRoadPlan.forcedEndpoints(points) else { return nil }
            return .init(from: ends.first.coordinate, to: ends.last.coordinate,
                seconds: ends.last.timestamp.timeIntervalSince(ends.first.timestamp), ownerRoad: true)
        }
    }

    /// The legs between consecutive positions of the trip that may be on the water: at least
    /// `RecallWaterHops.crossingMeters` long, within a quarter of an hour of a photo the local model
    /// read as water or as the inside of a cabin. Only these are measured for crossings, which keeps
    /// the areas read and asked for few.
    func waterLegs(workspace: TripWorkspace) throws -> [RecallWaterHops.Leg] {
        let scenes = try photoScenes(ids: Set(workspace.photos.map(\.id)))
        let marks = workspace.photos.compactMap { photo -> Date? in
            guard let time = photo.time, ["water", "aircraft_cabin_in_flight"].contains(scenes[photo.id] ?? "") else { return nil }
            return time
        }.sorted()
        func marked(_ start: Date, _ end: Date) -> Bool {
            var low = 0, high = marks.count
            while low < high { let middle = (low + high) / 2; if marks[middle] < start.addingTimeInterval(-15 * 60) { low = middle + 1 } else { high = middle } }
            return low < marks.count && marks[low] <= end.addingTimeInterval(15 * 60)
        }
        let positions = workspace.observations.filter {
            $0.origin != .timelineDerived && !$0.coordinate.isNullIsland && ($0.accuracyMeters ?? 0) <= 200
        }.sorted { ($0.timestamp, $0.id.uuidString) < ($1.timestamp, $1.id.uuidString) }
        return zip(positions, positions.dropFirst()).compactMap { a, b -> RecallWaterHops.Leg? in
            guard b.timestamp > a.timestamp, GeoMath.distance(a.coordinate, b.coordinate) >= RecallWaterHops.shortestLegMeters,
                  marked(a.timestamp, b.timestamp) else { return nil }
            return .init(start: a.timestamp, end: b.timestamp, from: a.coordinate, to: b.coordinate)
        }
    }

    /// The hops between consecutive firm positions that have a weak one between them (`RouteFirstWeakPositions`,
    /// stale exits included), at most a bridgeable gap apart.
    static func firmHopsAcrossWeakPositions(_ observations: [TrackObservation], owners: Set<UUID>,
                                            parameters: RouteFirstParameters) -> [OpenStreetMapAreas.Hop] {
        let ordered = RouteFirstJourneys.ordered(observations)
        let weak = Set(RouteFirstWeakPositions.flags(ordered, exempt: owners, parameters: parameters, staleExitsForFetching: true).map(\.observationID))
        var hops: [OpenStreetMapAreas.Hop] = [], previous: TrackObservation?, skipped = false
        for point in ordered {
            if weak.contains(point.id) { skipped = previous != nil; continue }
            if let previous, skipped {
                let seconds = point.timestamp.timeIntervalSince(previous.timestamp)
                if seconds <= parameters.maximumGapSeconds { hops.append(.init(from: previous.coordinate, to: point.coordinate, seconds: seconds)) }
            }
            previous = point; skipped = false
        }
        return hops
    }

    /// Whether the photo scenes of a hop say it was a train: a train or station seen at both ends,
    /// or from inside during the move, in at least two photos, and not outnumbered by photos taken
    /// inside a car. One label alone never says so: a single photo is misread too often.
    static func railSceneDecision(trainAtStart: Bool, trainAtEnd: Bool, trainDuring: Bool, trains: Int, cars: Int) -> Bool {
        guard trains >= 2, (trainAtStart && trainAtEnd) || trainDuring else { return false }
        return cars < trains
    }

    /// Why a hop that fits a railway is kept as a train ride, or nil when it is not. In a city with
    /// rail under most streets, being near a railway says little: when the photos can be read, a
    /// train or a station must be seen (`railSceneDecision`). Both ends within 250 m of the railway
    /// are enough when no photo could be read, and also when the one train or station seen is too
    /// few to decide but no more photos were taken inside a car: one such photo must not count
    /// against the train more than no reading at all. A ride longer than `longestNearRailwayRideMeters`
    /// is a train only when the photos say so: a long drive or a flight can begin and end by a railway too.
    static func railBasis(owner: Bool, sawTrain: Bool, judged: Bool, trains: Int, cars: Int, nearMeters: Double,
                          rideMeters: Double = 0) -> RecallRailLine.Basis? {
        if owner { return .owner }
        if sawTrain { return .photoScene }
        guard rideMeters <= longestNearRailwayRideMeters else { return nil }
        return nearMeters <= 250 && (!judged || (trains > 0 && cars < trains)) ? .nearRailway : nil
    }

    /// The longest ride taken for a train on the railway alone, with no photo that shows one.
    static let longestNearRailwayRideMeters = 200_000.0

    /// How far from the railway a ride's end may lie: `base`, or more for a position its photo says is
    /// coarse (half as much again as the error it reports, at most as far as the railway router snaps).
    /// A photo taken on a moving train is often placed a kilometre or more off the track.
    static func railReach(_ point: TrackObservation, base: Double) -> Double {
        max(base, min((point.accuracyMeters ?? 0) * 1.5, TransportNetworkRouter.longestSnapMeters))
    }

    /// Whether a ride that is not a train by its own photos goes on the train the ride before it was on:
    /// it starts at the very position that ride ended at (no stop between them), that position's photo
    /// shows a train or a station, and no photo of the ride was taken inside a car.
    /// A ride's end as the railway search takes it: a coarse position is joined to the track only within
    /// its `railReach`, so the error it reports is not held against it again (the router refuses a
    /// position whose error is too wide to be an exact stop; only the railway is drawn, not the point).
    static func railEnd(_ point: TrackObservation) -> TrackObservation {
        guard (point.accuracyMeters ?? 0) > 200 else { return point }
        return TrackObservation(sourceID: point.sourceID, segmentID: point.segmentID, timestamp: point.timestamp, coordinate: point.coordinate,
            accuracyMeters: nil, origin: point.origin, sourcePath: point.sourcePath, id: point.id)
    }

    static func continuesTrain(startsWhereTrainEnded: Bool, trainAtStart: Bool, cars: Int) -> Bool {
        startsWhereTrainEnded && trainAtStart && cars == 0
    }

    /// The choices of stored areas a ride from `from` to `to` is looked for in, in order: each area that
    /// holds both ends (those asked for railways and main roads first, at most two), then the areas
    /// along the straight line between them (a sample about every kilometre, at most 16) joined, when
    /// they hold both ends between them. Empty when no area holds the ends.
    static func railAreas(_ datasets: [NetworkDataset], from: GeoCoordinate, to: GeoCoordinate, marginMeters: Double) -> [[NetworkDataset]] {
        RailAreaIndex(datasets).areas(from: from, to: to, marginMeters: marginMeters)
    }

    /// The stored areas put in the order `railAreas` looks in them, each with the box its title names, read
    /// once: every hop of a trip asks the same areas, and reading thousands of titles again for each
    /// of up to 400 samples along a hop made this step wait on one core.
    struct RailAreaIndex {
        private struct Entry {
            let set: NetworkDataset
            /// Nil for an area that never holds a point (ferries) or whose extent, not a title, says what it holds.
            let box: OpenStreetMapAreas.Box?
            let never: Bool
        }
        private let entries: [Entry]

        init(_ datasets: [NetworkDataset]) {
            let keyed = datasets.map { (set: $0, automatic: $0.title.hasPrefix(LibrarySession.autoStreetsTitle), id: $0.id.uuidString) }
                .sorted { a, b in a.automatic == b.automatic ? a.id < b.id : !a.automatic }
            entries = keyed.map { item in
                let set = item.set
                if set.title.hasPrefix(LibrarySession.autoFerriesTitle) { return Entry(set: set, box: nil, never: true) }
                let named = set.title.hasPrefix(LibrarySession.autoStreetsTitle) || set.title.hasPrefix(LibrarySession.autoMainTitle)
                return Entry(set: set, box: named ? OpenStreetMapAreas.Box(fileTitle: set.title) : nil, never: false)
            }
        }

        private func holds(_ entry: Entry, _ point: GeoCoordinate, marginMeters: Double) -> Bool {
            if entry.never { return false }
            if let box = entry.box { return OpenStreetMapAreas.Box(point, point, padMeters: marginMeters).intersects(box) }
            return entry.set.coverageExtentV1?.contains(point, marginMeters: marginMeters) == true
        }

        func areas(from: GeoCoordinate, to: GeoCoordinate, marginMeters: Double) -> [[NetworkDataset]] {
            let single = entries.filter { entry in [from, to].allSatisfy { holds(entry, $0, marginMeters: marginMeters) } }.prefix(2).map { [$0.set] }
            let steps = max(1, min(400, Int(GeoMath.distance(from, to) / 1_000)))
            let samples = (0...steps).compactMap { GeoMath.interpolate(from, to, fraction: Double($0) / Double(steps)) }
            let along = Array(entries.filter { entry in samples.contains { holds(entry, $0, marginMeters: marginMeters) } }.prefix(16))
            let joined = along.count > 1 && [from, to].allSatisfy({ end in along.contains { holds($0, end, marginMeters: marginMeters) } })
                ? [along.map(\.set)] : []
            return Array(single) + joined
        }
    }

    /// Whether a stored area holds a position for a train ride. An automatic area holds the rectangle it
    /// was asked for, named in its title: what came back reaches far beyond it along the ways that cross
    /// it, without the railways beside them out there. A file the owner imported holds its data's extent.
    static func railHolds(_ set: NetworkDataset, _ point: GeoCoordinate, marginMeters: Double) -> Bool {
        if set.title.hasPrefix(autoFerriesTitle) { return false }
        guard set.title.hasPrefix(autoStreetsTitle) || set.title.hasPrefix(autoMainTitle),
              let box = OpenStreetMapAreas.Box(fileTitle: set.title) else {
            return set.coverageExtentV1?.contains(point, marginMeters: marginMeters) == true
        }
        return OpenStreetMapAreas.Box(point, point, padMeters: marginMeters).intersects(box)
    }

    /// Called in the analysis write transaction, after the new analysis is stored. A train ride found
    /// for a move the new analysis keeps as it was (same start and end, in time and place) is kept for
    /// that move, so it stays drawn until the rides are looked for again.
    func carryRecallRailLines(tripID: UUID, previous: TripAnalysis, analysis: TripAnalysis) throws {
        let old = try database.entities("recallRailLine", as: RecallRailLine.self).filter { $0.tripID == tripID && $0.analysisID == previous.id }
        guard !old.isEmpty else { return }
        let current = try tripWorkspace(tripID: tripID)
        guard current.analysis?.id == analysis.id, !current.isAnalysisStale else { return }
        let historical: TripWorkspace
        do { historical = try tripWorkspace(tripID: tripID, analysisID: previous.id) }
        catch is CancellationError { throw CancellationError() }
        catch { return }
        let pairs = RecallMovementMatch.pairs(old: RecallMovementMatch.spans(previous, observations: historical.observations),
                                              new: RecallMovementMatch.spans(analysis, observations: current.observations))
        for line in old {
            guard let movementID = pairs[line.movementID] else { continue }
            let carried = RecallRailLine(id: UUID(), tripID: tripID, analysisID: analysis.id, movementID: movementID, start: line.start,
                end: line.end, geometry: line.geometry, datasetID: line.datasetID, basis: line.basis, line: line.line)
            try database.insert(carried, id: carried.id, kind: "recallRailLine")
        }
    }

    /// What the owner saved for the hops of a trip that a train check reads: each hop's mode, and the
    /// hops with saved stages or a pinned route.
    struct RailOwnerChoices: Equatable {
        let modes: [UUID: TravelMode]
        let staged: Set<UUID>
        /// The hops whose saved choice differs in `other`.
        func changed(_ other: RailOwnerChoices) -> Set<UUID> {
            Set(modes.keys).union(other.modes.keys).union(staged).union(other.staged)
                .filter { modes[$0] != other.modes[$0] || staged.contains($0) != other.staged.contains($0) }
        }
    }
    func railOwnerChoices(workspace: TripWorkspace) throws -> RailOwnerChoices {
        RailOwnerChoices(modes: try acceptedRecallMovementModes(workspace: workspace),
            staged: Set(try activeRecallRoutePartitions(workspace: workspace).map(\.movementID))
                .union(try activeRecallPinnedRoutes(workspace: workspace).map(\.movementID)))
    }

    /// Capture times of the trip's photos the local model read as an aircraft on the ground.
    func aircraftOnGroundTimes(workspace: TripWorkspace) throws -> [Date] {
        let scenes = try photoScenes(ids: Set(workspace.photos.map(\.id)))
        return workspace.photos.compactMap { scenes[$0.id] == "aircraft_on_ground" ? $0.time : nil }
    }

    /// The train rides drawn for a trip. On a trip the owner says had no train, only the rides the
    /// owner saved as one; the inferred lines stay stored, also through a later inference run, and
    /// return when that is taken back.
    public func recallRailLines(tripID: UUID) throws -> [RecallRailLine] {
        try remembered(\.railLines, key: tripID, same: ==) {
            let inferred = !(try tripUnusedModes(tripID: tripID)).contains(.rail)
            let lines = try database.rowsOfTrip(kind: "recallRailLine", tripID: tripID).map { try database.decodeAll($0, as: RecallRailLine.self) }
                ?? database.entities("recallRailLine", as: RecallRailLine.self)
            return lines.filter { $0.tripID == tripID && (inferred || $0.basis == .owner) }
        }
    }

    /// Parses the areas the next groups of rides are looked for in, on the threads of `roadGraphs`, while this
    /// group's rides are looked for in its own: `network(source:)` takes an area parsed ahead as it is, so
    /// what is found is what the one-at-a-time order finds. Within the store's room; an area whose bytes cannot
    /// be read here is left for `network(source:)` to meet as before.
    func parseRailAreasAhead(_ upcoming: [[NetworkDataset]]) {
        guard routingWorkers > 1 else { return }
        // The bytes are read and checked against the digest by the thread that parses the area, as the
        // route-first matching does (`parseRouteFirstRoadsAhead`): reading and hashing a whole area here
        // held up the session for each of the next groups' areas, one after the other.
        let reader = database.networkBytesReader
        let stamp = RoutingTuning.keepsReads && !RoutingTuning.verifies ? try? database.networkBytesStamp() : nil
        for areas in upcoming {
            for source in areas {
                let key = RetainedRoadNetworkKey(source)
                if networkCache?.key == key || roadGraphs.holds(key) { continue }
                let id = source.id, digest = source.contentDigest
                roadGraphs.parseAhead(key, read: {
                    reader(id).flatMap { SHA256.hash(data: $0).map({ String(format: "%02x", $0) }).joined() == digest ? $0 : nil }
                }, checkedAt: stamp, nodeCount: source.nodeCount, modes: [])
            }
        }
    }

    /// The railways of the first of `sources`, as many as are parsed at once within the road store's room, read, checked
    /// against their digests and parsed side by side. An area that cannot be read is left out, for `network(source:)`
    /// to meet as before; so is every one when the library changed meanwhile.
    private func railwaysAhead(_ sources: [NetworkDataset]) throws -> [(RetainedRoadNetworkKey, RoadNetwork)] {
        guard routingWorkers > 1, RoutingTuning.keepsReads, !RoutingTuning.verifies, let stamp = try? database.networkBytesStamp() else { return [] }
        var batch: [(key: RetainedRoadNetworkKey, id: UUID, digest: String)] = [], seen = Set<RetainedRoadNetworkKey>(), nodes = 0
        for source in sources where seen.insert(RetainedRoadNetworkKey(source)).inserted {
            guard batch.isEmpty || (batch.count < routingWorkers * 4 && nodes + source.nodeCount <= RoadHolding.standard.parsedAheadNodes) else { break }
            batch.append((RetainedRoadNetworkKey(source), source.id, source.contentDigest)); nodes += source.nodeCount
        }
        let reader = database.networkBytesReader
        let parsed = try ParallelWork.orderedMap(batch, width: routingWorkers) { area -> RoadNetwork? in
            guard let data = reader(area.id), SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == area.digest else { return nil }
            return try? OSMNetworkParser.parse(data, includeTransportWays: area.key.includesTransportWays).railwaysOnly()
        }
        guard (try? database.networkBytesStamp()) == stamp else { return [] }
        return zip(batch, parsed).compactMap { area, rails in
            guard let rails else { return nil }
            noteBytesVerified(area.key)
            return (area.key, rails)
        }
    }

    /// The moves of `analysis` that overlap any of `days`: the train rides `inferRecallRailLines(moves:)`
    /// looks at again after a recalculation of those days (the other days' rides went along with their moves).
    public static func movementIDs(of analysis: TripAnalysis, overlapping days: [TripRecallDay]) -> Set<UUID> {
        Set(analysis.movements.filter { movement in days.contains { $0.overlaps(start: movement.start, end: movement.end) } }.map(\.id))
    }

    /// The moves of the trip's current analysis on `days` that have no road of that analysis: after an analysis
    /// that kept every unchanged road (a photo taken out or put back), the only ones whose roads are matched
    /// again; a move whose ends changed lost its road with the change (`carryUnchangedRecallRoads`).
    public func movesWithoutRoad(tripID: UUID, on days: [TripRecallDay]) throws -> Set<UUID> {
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale else { return [] }
        let moves = Self.movementIDs(of: analysis, overlapping: days)
        guard !moves.isEmpty else { return [] }
        let routed = Set(try roadProposals(for: moves).filter { proposal in
            proposal.tripID == tripID && proposal.analysisID == analysis.id && proposal.analysisSignature == analysis.inputSignature &&
                !proposal.isPartial && proposal.unknownReason == nil && proposal.options.contains { $0.path.feasibleUnderProfile == true }
        }.map(\.movementID))
        return moves.subtracting(routed)
    }

    /// Finds the hops of a trip that were train rides and keeps their lines. `scene` asks where a
    /// photo was taken (a local vision model), with the photo's context over `days` (the chronology's;
    /// empty: the trip's own); without it the decision rests on the railway alone.
    /// A photo whose earlier request was lost or unreadable is not sent again, and a lost or
    /// unreadable answer here is kept the same way the background reading keeps it. `progress` hears how
    /// many of the hops that could be train rides are checked. With `places` each ride found is named
    /// from that store's lines and drawn along the line between its stations; a ride the store cannot
    /// be asked about (unplugged, unreadable) keeps the name an earlier calculation gave it.
    @discardableResult public func inferRecallRailLines(tripID: UUID,
        scene: LocalAIAsker? = nil, days: [TripRecallDay] = [], places: OfflinePlaceStore? = nil,
        touching photoIDs: Set<UUID>? = nil, moves: Set<UUID>? = nil,
        progress: (@Sendable (_ done: Int, _ total: Int) -> Void)? = nil) async throws -> [RecallRailLine] {
        // A store that holds no lines (a hosted pack) is not asked: the rides keep the names they have.
        let places = places?.forTransit
        var railTrace = SnapshotStepTrace("rail rides")
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let datasets = try networkDatasets().filter { $0.includesTransportWays == true && $0.coverageExtentV1 != nil }
        let railIndex = RailAreaIndex(datasets)
        let choices = try railOwnerChoices(workspace: workspace)
        let accepted = choices.modes
        let ownerTrains = Set(accepted.filter { $0.value == .rail }.keys)
        let saved = choices.staged.union(accepted.keys).subtracting(ownerTrains)
            // An aircraft taxiing beside a runway can run at train speed alongside an airport rail link.
            .union(TaxiHops.movementIDs(analysis.movements, observations: byID,
                groundScenes: try aircraftOnGroundTimes(workspace: workspace),
                airports: try flightAirports(tripID: workspace.revision.trip.id)).subtracting(accepted.keys))
        // Candidate hops: ground speed for a train, far enough that a walk would not explain it.
        var candidates: [(movement: MovementCandidate, first: TrackObservation, last: TrackObservation, options: [[NetworkDataset]])] = []
        // With `photoIDs` only the hops those photos were taken at or during are looked at again (the
        // photos a ride's end and middle are read from); every other hop keeps the line it has.
        let touchTimes = photoIDs.map { ids in workspace.photos.filter { ids.contains($0.id) }.compactMap(\.time) }
        var touched = Set<UUID>()
        for movement in analysis.movements {
            // With `moves` (the hops whose mode the owner just saved) only those are looked at again, a saved
            // one too: its ride found before goes when another mode was saved, and stays for a saved train.
            if let moves {
                guard moves.contains(movement.id) else { continue }
                touched.insert(movement.id)
            }
            let points = movement.pointIDs.compactMap { byID[$0] }.sorted { $0.timestamp < $1.timestamp }
            guard let first = points.first, let last = points.last else { continue }
            // A touched hop counts as looked at even when it is passed over below: a photo newly read as an
            // aircraft on the ground makes a taxi of it, and the ride found before goes as in a whole-trip run.
            if let touchTimes {
                let from = first.timestamp.addingTimeInterval(-5 * 60), to = last.timestamp.addingTimeInterval(5 * 60)
                guard touchTimes.contains(where: { $0 >= from && $0 <= to }) else { continue }
                touched.insert(movement.id)
            }
            guard !saved.contains(movement.id) else { continue }
            let meters = GeoMath.distance(first.coordinate, last.coordinate)
            let seconds = last.timestamp.timeIntervalSince(first.timestamp)
            let owner = ownerTrains.contains(movement.id)
            guard owner || (!workspace.unusedModes(from: movement.start, to: movement.end).contains(.rail) && seconds >= 120 && (1_200...OpenStreetMapAreas.longestGroundHopMeters).contains(meters) && (2.5...70).contains(meters / seconds)),
                  case let options = railIndex.areas(from: first.coordinate, to: last.coordinate,
                      marginMeters: max(Self.railReach(first, base: owner ? 1_000 : 600), Self.railReach(last, base: owner ? 1_000 : 600))),
                  !options.isEmpty
            else { continue }
            candidates.append((movement, first, last, options))
        }
        railTrace.step("candidates (\(candidates.count) of \(analysis.movements.count) moves)")
        var lines: [RecallRailLine] = []
        // Each line's ride and ends, for the store's questions after the search (one per line, in order).
        var rides: [(ride: TransitLineMatcher.Ride, ends: [E7Point])] = []
        // Rides the store could not be asked about: they keep an earlier calculation's name.
        var unasked = Set<UUID>()
        // Scenes already read (and kept) are used as they are; only unread photos go to the model,
        // and what it says is kept for next time.
        var scenes: [UUID: String] = (try? photoScenes()) ?? [:]
        var asked = (try? unconfirmedScenePhotoIDs()) ?? []
        var lostInARow = 0
        // What the scene questions carry about each photo, made at the first question.
        var contextSource: LocalAIContextSource?
        func source() -> LocalAIContextSource? {
            if contextSource == nil { contextSource = try? localAIContextSource(workspace: workspace, days: days, places: places) }
            return contextSource
        }
        func photos(near time: Date) -> [UUID] {
            workspace.photos.compactMap { photo in photo.time.map { (photo.id, abs($0.timeIntervalSince(time))) } }
                .filter { $0.1 <= 5 * 60 }.sorted { $0.1 < $1.1 }.prefix(1).map(\.0)
        }
        func photos(between start: Date, and end: Date) -> [UUID] {
            workspace.photos.compactMap { photo in photo.time.flatMap { $0 > start && $0 < end ? (photo.id, $0) : nil } }
                .sorted { $0.1 < $1.1 }.prefix(3).map(\.0)
        }
        var checked = 0
        // Rides by a railway that are not trains by their own photos: still one if they go on from a
        // train ride (`continuesTrain`, below, once all are found).
        var following: [(candidate: (movement: MovementCandidate, first: TrackObservation, last: TrackObservation, options: [[NetworkDataset]]),
                         path: TransportNetworkPath, datasetID: UUID, trainAtStart: Bool, cars: Int)] = []
        func found(_ candidate: (movement: MovementCandidate, first: TrackObservation, last: TrackObservation, options: [[NetworkDataset]]),
                   path: TransportNetworkPath, datasetID: UUID, basis: RecallRailLine.Basis, owner: Bool) {
            let line = RecallRailLine(id: UUID(), tripID: tripID, analysisID: analysis.id, movementID: candidate.movement.id,
                start: candidate.first.timestamp, end: candidate.last.timestamp, geometry: path.geometry,
                datasetID: datasetID, basis: basis)
            let fixes = candidate.movement.pointIDs.compactMap { byID[$0] }
                .filter { $0.id != candidate.first.id && $0.id != candidate.last.id && ($0.accuracyMeters ?? 0) <= 200 }
                .sorted { $0.timestamp < $1.timestamp }.map(\.coordinate)
            let ride = TransitLineMatcher.Ride(start: candidate.first.coordinate, end: candidate.last.coordinate,
                departure: candidate.first.timestamp, arrival: candidate.last.timestamp,
                radius: owner ? 600 : max(candidate.first.accuracyMeters ?? 0, candidate.last.accuracyMeters ?? 0),
                fixes: fixes, pathWays: Set(path.wayIDs))
            let ends = [candidate.first.coordinate, candidate.last.coordinate].map { E7Point(latitude: $0.latitude, longitude: $0.longitude) }
            rides.append((ride, ends))
            lines.append(line)
        }
        // A ride is looked for in its first choice of areas; one with no railway near both ends or none
        // fitting between them in those is looked for in the next. Only the first round counts as progress.
        var pending = Array(candidates.indices)
        // The railways of the areas this search has read, kept for the groups that follow in it: rides in neighbouring
        // regions are offered the same stored areas again and again, and each was read, checked and parsed anew each
        // time. Only the railways, all a ride is routed on: a whole area's streets left room for few areas.
        // Held only while the search runs and within the nodes the road store holds ahead; an area is taken again
        // only while its checked bytes still stand for the library as it is (`bytesAlreadyVerified`).
        var held: [RetainedRoadNetworkKey: RoadNetwork] = [:], heldOrder: [RetainedRoadNetworkKey] = []
        var heldNodes = 0
        let heldLimit = RoadHolding.standard.parsedAheadNodes
        func keepHeld(_ key: RetainedRoadNetworkKey, _ rails: RoadNetwork) {
            guard held[key] == nil, rails.nodes.count <= heldLimit else { return }
            while heldNodes + rails.nodes.count > heldLimit, let oldest = heldOrder.first {
                heldOrder.removeFirst()
                heldNodes -= held.removeValue(forKey: oldest)?.nodes.count ?? 0
            }
            held[key] = rails; heldOrder.append(key); heldNodes += rails.nodes.count
        }
        func railsOfArea(_ source: NetworkDataset) throws -> RoadNetwork {
            let key = RetainedRoadNetworkKey(source)
            if let rails = held[key], bytesAlreadyVerified(key) { return rails }
            let rails = try network(source: source).railwaysOnly()
            if let old = held.removeValue(forKey: key) { heldNodes -= old.nodes.count; heldOrder.removeAll { $0 == key } }
            keepHeld(key, rails)
            return rails
        }
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        var yieldNs: UInt64 = 0, aheadNs: UInt64 = 0, loadNs: UInt64 = 0, topologyNs: UInt64 = 0, routeNs: UInt64 = 0, judgeNs: UInt64 = 0, groupCount = 0
        for round in 0..<3 where !pending.isEmpty {
            var railed = Set<Int>()
            let groups = Dictionary(grouping: pending.filter { candidates[$0].options.count > round }) {
                candidates[$0].options[round].map(\.id.uuidString).joined(separator: "+")
            }
            // In the order of the areas' names: a dictionary's own order differs from one launch to the
            // next, and the order the groups are taken in decides which photos' scenes are read first.
            let order = groups.keys.sorted()
            for (position, key) in order.enumerated() {
                // Each area's rides are a long stretch of work: a mode the owner saves meanwhile is let in
                // between them, and what it changed is looked at again before the lines are written.
                let yieldStart = now()
                await Task.yield()
                yieldNs += now() - yieldStart
                guard let members = groups[key] else { continue }
                let aheadStart = now()
                // An area this group needs and nobody holds is read together with the next groups' areas, side by side.
                let needed = groups[key]?.first.map { candidates[$0].options[round] } ?? []
                if needed.contains(where: { held[RetainedRoadNetworkKey($0)] == nil }) {
                    let upcoming = order[position...].flatMap { groups[$0]?.first.map { candidates[$0].options[round] } ?? [] }
                    for (key, rails) in try railwaysAhead(upcoming.filter { held[RetainedRoadNetworkKey($0)] == nil }) { keepHeld(key, rails) }
                }
                aheadNs += now() - aheadStart
                let group = members.map { candidates[$0] }
                let groupStart = checked
                defer { if round == 0 { checked = groupStart + group.count; progress?(checked, candidates.count) } }
                try Task.checkCancellation()
                groupCount += 1
                let loadStart = now()
                guard let areas = group.first?.options[round], let datasetID = areas.first?.id else { continue }
                // A plain loop, not `areas.map { try railsOfArea($0) }`: a closure that captures the held areas
                // is refused on the actor ("sending 'held' risks causing data races") by Swift 6.4.
                var joined: [RoadNetwork]? = []
                if areas.count > 1 {
                    for area in areas {
                        guard let rails = try? railsOfArea(area) else { joined = nil; break }
                        joined?.append(RoadNetwork.railways(joining: [rails]))
                    }
                }
                guard let network = areas.count == 1 ? (try? railsOfArea(areas[0])) : joined.map({ RoadNetwork.railways(joining: $0) })
                else { continue }
                loadNs += now() - loadStart
                let topologyStart = now()
                let rails = TransportNetworkRouter.topology(in: network, mode: .rail)
                guard !rails.ways.isEmpty else { continue }
                let railNodes = Array(rails.nodes.values.map(\.coordinate))
                topologyNs += now() - topologyStart
                let routeStart = now()
                func nearestRail(_ point: GeoCoordinate) -> Double {
                    railNodes.reduce(Double.infinity) { min($0, GeoMath.distance($1, point)) }
                }
                // Each ride's railway is a function of the area's network and its two ends alone, so the rides
                // are routed on every core at once; what follows (scenes, line names) is taken in order.
                // A trip in one area is one group: its rides are routed a batch at a time, other calls let in
                // between batches; each ride's railway is the same whichever batch it is routed in.
                var routed: [(near: Double, reached: Bool, path: TransportNetworkPath?)] = []
                let batch = max(1, routingWorkers) * 4
                for start in stride(from: 0, to: group.count, by: batch) {
                    if start > 0 { await Task.yield(); try Task.checkCancellation() }
                    routed += try ParallelWork.orderedMap(Array(group[start..<min(start + batch, group.count)]),
                                                          width: routingWorkers) { candidate -> (near: Double, reached: Bool, path: TransportNetworkPath?) in
                        let nearFirst = nearestRail(candidate.first.coordinate), nearLast = nearestRail(candidate.last.coordinate)
                        let near = max(nearFirst, nearLast)
                        let base = ownerTrains.contains(candidate.movement.id) ? 1_000.0 : 600
                        let reachFirst = Self.railReach(candidate.first, base: base), reachLast = Self.railReach(candidate.last, base: base)
                        guard nearFirst <= reachFirst, nearLast <= reachLast else { return (near, false, nil) }
                        let path = (try? TransportNetworkRouter.candidates(in: network, mode: .rail,
                            points: [Self.railEnd(candidate.first), Self.railEnd(candidate.last)], maximumSnapDistance: max(reachFirst, reachLast)))?
                            .filter(\.feasibleUnderProfile).min(by: { $0.distanceMeters < $1.distanceMeters })
                        return (near, true, path)
                    }
                }
                routeNs += now() - routeStart
                let judgeStart = now()
                defer { judgeNs += now() - judgeStart }
                for (offset, candidate) in group.enumerated() {
                    try Task.checkCancellation()
                    let near = routed[offset].near
                    let owner = ownerTrains.contains(candidate.movement.id)
                    guard routed[offset].reached else { continue }
                    // Only a hop by a railway is worth a count of its own; the quick ones show at the group's end.
                    if round == 0 { progress?(groupStart + offset, candidates.count) }
                    guard let path = routed[offset].path else { continue }
                    // A railway that loops far around is not how anyone travelled between the two photos.
                    let straight = GeoMath.distance(candidate.first.coordinate, candidate.last.coordinate)
                    guard path.distanceMeters <= straight * 1.7 + 2_000 else { continue }
                    railed.insert(members[offset])
                    var trainAtStart = false, trainAtEnd = false, trainDuring = false
                    var trains = 0, cars = 0, judged = false
                    if !owner {
                        let start = photos(near: candidate.first.timestamp), end = photos(near: candidate.last.timestamp)
                        let during = photos(between: candidate.first.timestamp, and: candidate.last.timestamp)
                        for id in Array(Set(start + end + during)) {
                            let setting: String?
                            if let known = scenes[id] { setting = known }
                            else if let scene, !asked.contains(id), lostInARow < Self.lostAnswerLimit,
                                    let answer = (try? await askScene(id, source: source(), ask: scene)) ?? nil {
                                // Only a real answer is kept as a scene; a request that was never sent is
                                // tried again later, one whose answer was lost or unreadable is not.
                                try Task.checkCancellation()
                                if case .answerLost = answer { lostInARow += 1 } else { lostInARow = 0 }
                                switch answer {
                                case .answered(let verdict):
                                    setting = PhotoSceneContext.reading(verdict).setting
                                    scenes[id] = setting
                                case .notSent: setting = nil
                                case .answerLost(let model):
                                    setting = nil; asked.insert(id)
                                    try? recordAIRequestOutcome(photoID: id, feature: .sceneReading, status: .resultUnconfirmed, rawText: "", model: model)
                                case .invalid(let raw, let model):
                                    setting = nil; asked.insert(id)
                                    try? recordAIRequestOutcome(photoID: id, feature: .sceneReading, status: .invalidAnswer, rawText: raw, model: model)
                                }
                            }
                            else { setting = nil }
                            guard let setting, !setting.isEmpty else { continue }
                            judged = true
                            // A ride at ground speed by a railway is no flight: a cabin seen on it is a
                            // train car the model took for an aircraft's.
                            if setting == "train_or_station" || setting == "aircraft_cabin_in_flight" {
                                trains += 1
                                if start.contains(id) { trainAtStart = true }
                                if end.contains(id) { trainAtEnd = true }
                                if during.contains(id) { trainDuring = true }
                            }
                            if setting == "vehicle" { cars += 1 }
                        }
                    }
                    let sawTrain = Self.railSceneDecision(trainAtStart: trainAtStart, trainAtEnd: trainAtEnd,
                        trainDuring: trainDuring, trains: trains, cars: cars)
                    guard let basis = Self.railBasis(owner: owner, sawTrain: sawTrain, judged: judged, trains: trains, cars: cars,
                        nearMeters: near, rideMeters: straight) else {
                        if !owner { following.append((candidate, path, datasetID, trainAtStart, cars)) }
                        continue
                    }
                    found(candidate, path: path, datasetID: datasetID, basis: basis, owner: owner)
                }
            }
            pending = pending.filter { !railed.contains($0) }
        }
        railTrace.step("areas (\(groupCount) groups): yield \(yieldNs / 1_000_000) ms, parse ahead \(aheadNs / 1_000_000) ms, network load \(loadNs / 1_000_000) ms, topology \(topologyNs / 1_000_000) ms, route \(routeNs / 1_000_000) ms, judge \(judgeNs / 1_000_000) ms; \(NetworkTakeTiming.line())")
        // A ride whose own photos are too few for a train, but which starts, with no stop, at a train photo
        // where a train ride found above ended, is that train going on; each one found may let the next in.
        var joined = true
        while joined {
            joined = false
            let trainEnds = Set(lines.compactMap { line in candidates.first { $0.movement.id == line.movementID }?.last.id })
            for (index, entry) in following.enumerated().reversed()
            where Self.continuesTrain(startsWhereTrainEnded: trainEnds.contains(entry.candidate.first.id), trainAtStart: entry.trainAtStart, cars: entry.cars) {
                found(entry.candidate, path: entry.path, datasetID: entry.datasetID, basis: .photoScene, owner: false)
                following.remove(at: index); joined = true
            }
        }
        // The store is asked about every ride once they are all found: each ride on its own connection,
        // on every core, and the answers taken in ride order as one store in use answered them in turn
        // (`askEach`: a store that became unreadable is given up for the rides after it). The search loop
        // asked without looking at the task's cancellation, so this asking does not look at it either: a
        // cancellation met once the rides are found still lets the lines be written and returned.
        // The workers left over go to each ride's changes (all of them for one ride).
        let workers = routingWorkers, rideWidth = max(1, workers / max(1, min(rides.count, workers)))
        let outcomes = try OfflinePlaceStoreInUse.askEach(rides, of: places, width: workers, observesTask: false,
                                                          covering: \.ends) { reader, asked in
            try TransitLineMatcher.outcome(asked.ride, reader: reader, storeBuildID: places?.buildID ?? "",
                                      languages: AppLanguage.placeNameLanguages, width: rideWidth)
        }
        railTrace.step("line names (\(rides.count) rides)")
        for (index, outcome) in outcomes.enumerated() {
            switch outcome {
            case .matched(let match)?: lines[index].line = match.label; lines[index].geometry = match.geometry
            case .ambiguous?, .unmatched?: break
            case nil: unasked.insert(lines[index].id)
            }
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            // Other calls ran between the areas above. A trip analysed again, or whose ruled-out modes changed,
            // meanwhile gets nothing written: what was found was found for the trip as it was. A hop whose mode,
            // stages or pinned route the owner saved meanwhile keeps the line it has; the save's follow-up looks at it.
            let now = try tripWorkspace(tripID: tripID)
            guard now.analysis?.id == analysis.id, !now.isAnalysisStale, now.unusedModes == workspace.unusedModes,
                  now.dayUnusedModes == workspace.dayUnusedModes else {
                try database.execute("COMMIT"); return []
            }
            let resaved = choices.changed(try railOwnerChoices(workspace: now))
            lines.removeAll { resaved.contains($0.movementID) }
            // While the owner rules trains out nothing is inferred, so the lines inferred before for
            // this analysis are kept as they are: they are not drawn, and return with the rule taken back.
            let ruledOut = workspace.unusedModes.contains(.rail)
            let stored = try database.entities("recallRailLine", as: RecallRailLine.self).filter { $0.tripID == tripID }
            // A ride the store was not asked about keeps the name (and the line's track) it had for this move.
            let named = Dictionary(stored.filter { $0.analysisID == analysis.id && $0.line != nil }.map { ($0.movementID, $0) },
                                   uniquingKeysWith: { first, _ in first })
            for index in lines.indices where unasked.contains(lines[index].id) {
                guard let old = named[lines[index].movementID], old.start == lines[index].start, old.end == lines[index].end else { continue }
                lines[index].line = old.line; lines[index].geometry = old.geometry
            }
            for old in stored {
                if old.analysisID == analysis.id, resaved.contains(old.movementID) { continue }
                // A run over some hops keeps this analysis's other rides; rows of older analyses go, as in a run over all.
                if photoIDs != nil || moves != nil, old.analysisID == analysis.id, !touched.contains(old.movementID) { continue }
                if ruledOut, old.basis != .owner, old.analysisID == analysis.id, !saved.contains(old.movementID),
                   !ownerTrains.contains(old.movementID) { continue }
                try database.execute("DELETE FROM entities WHERE id=? AND kind='recallRailLine'", [.text(old.id.uuidString)])
            }
            for line in lines { try database.insert(line, id: line.id, kind: "recallRailLine") }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return lines.sorted { $0.start < $1.start }
    }

    /// The railway between the first and last of the given points, from the retained rail data,
    /// for a train the owner is choosing. Nothing about it is checked against photo scenes.
    public func railwayPath(from start: GeoCoordinate, to end: GeoCoordinate, departure: Date, arrival: Date) throws -> [GeoCoordinate]? {
        let datasets = try networkDatasets().filter { set in
            set.includesTransportWays == true && [start, end].allSatisfy { Self.railHolds(set, $0, marginMeters: 1_000) }
        }
        let points = [TrackObservation(sourceID: UUID(), segmentID: "owner", timestamp: departure, coordinate: start, accuracyMeters: nil, origin: .photoGPS, sourcePath: "", id: UUID()),
                      TrackObservation(sourceID: UUID(), segmentID: "owner", timestamp: max(arrival, departure.addingTimeInterval(1)), coordinate: end, accuracyMeters: nil, origin: .photoGPS, sourcePath: "", id: UUID())]
        for dataset in datasets {
            try Task.checkCancellation()
            let loadStart = DispatchTime.now().uptimeNanoseconds
            let loaded = try? railwayArea(dataset)
            RailwayPathTiming.add(load: DispatchTime.now().uptimeNanoseconds - loadStart)
            guard let network = loaded else { continue }
            let routeStart = DispatchTime.now().uptimeNanoseconds
            let found = (try? TransportNetworkRouter.candidates(in: network, mode: .rail, points: points, maximumSnapDistance: 1_000))?
                .min(by: { $0.distanceMeters < $1.distanceMeters })
            RailwayPathTiming.add(route: DispatchTime.now().uptimeNanoseconds - routeStart)
            guard let path = found else { continue }
            return path.geometry
        }
        return nil
    }

    /// The area as `network(source:)` gives it, kept for the next lines of the trip while its bytes' check stands (not read, hashed
    /// and parsed again for each line).
    private func railwayArea(_ source: NetworkDataset) throws -> RoadNetwork {
        let key = RetainedRoadNetworkKey(source)
        if bytesAlreadyVerified(key), let held = routingMemo.railAreas.use(key) { RailwayPathTiming.hit(); return held }
        let network = try network(source: source)
        if RoutingTuning.keepsReads { routingMemo.railAreas.keep(key, network, limit: RoadHolding.standard.parsedAheadNodes) }
        return network
    }
}



/// Where the lines drawn from the railways spend their time (TRAILBACK_RPC_TRACE or TRAILBACK_SNAPSHOT_TRACE), taken with `line()`.
public enum RailwayPathTiming {
    private static let on = ProcessInfo.processInfo.environment["TRAILBACK_SNAPSHOT_TRACE"] != nil || ProcessInfo.processInfo.environment["TRAILBACK_RPC_TRACE"] == "1"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var loadNs: UInt64 = 0, routeNs: UInt64 = 0, loads = 0, hits = 0
    static func add(load ns: UInt64) { guard on else { return }; lock.lock(); loadNs += ns; loads += 1; lock.unlock() }
    static func add(route ns: UInt64) { guard on else { return }; lock.lock(); routeNs += ns; lock.unlock() }
    static func hit() { guard on else { return }; lock.lock(); hits += 1; lock.unlock() }
    public static func line() -> String {
        guard on else { return "" }
        lock.lock(); defer { lock.unlock() }
        let text = "railways: \(loads) areas asked (\(hits) held), loading \(loadNs / 1_000_000) ms, routing \(routeNs / 1_000_000) ms"
        loadNs = 0; routeNs = 0; loads = 0; hits = 0
        return text
    }
}
