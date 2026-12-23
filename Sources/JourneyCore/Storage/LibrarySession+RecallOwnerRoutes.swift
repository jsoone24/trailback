import Foundation

/// A stored road area a drawn route can be found along: its extent and how detailed it is, read from
/// the catalogue alone (no road bytes, no proposals).
public struct OwnerRouteArea: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let digest: String
    public let extent: NetworkCoverageExtent
    public let nodeCount: Int
    /// A main-roads area (railways and main roads only); a walk prefers a streets area.
    public let includesTransportWays: Bool
    public let attribution: String
    public let licenseURL: String?
    public init(id: UUID, digest: String, extent: NetworkCoverageExtent, nodeCount: Int, includesTransportWays: Bool,
                attribution: String, licenseURL: String?) {
        self.id = id; self.digest = digest; self.extent = extent; self.nodeCount = nodeCount
        self.includesTransportWays = includesTransportWays; self.attribution = attribution; self.licenseURL = licenseURL
    }
    /// Road nodes per square degree: the most detailed area is tried first.
    var density: Double {
        Double(nodeCount) / max((extent.north - extent.south) * extent.longitudeSpan, 1e-9)
    }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.digest == rhs.digest }
}

extension LibrarySession {
    /// The stored areas a drawn leg can be routed in: every road area with a known extent, without the
    /// ferry-only areas, which hold no road.
    public func ownerRouteAreas() throws -> [OwnerRouteArea] {
        try networkDatasets().compactMap { dataset in
            guard !dataset.title.hasPrefix(Self.autoFerriesTitle) else { return nil }
            let transport = dataset.includesTransportWays == true
            let extent = transport ? dataset.verifiedRoadSubsetMetadata?.extent : dataset.coverageExtentV1
            guard let extent, extent.isUsable else { return nil }
            return OwnerRouteArea(id: dataset.id, digest: dataset.contentDigest, extent: extent, nodeCount: dataset.nodeCount,
                includesTransportWays: transport, attribution: dataset.attribution, licenseURL: dataset.licenseURL)
        }
    }

    /// The walking path between two readings that photos without a position of their own stand on
    /// (`RecallEstimateOnLine.walkPairs`), in a stored area that holds both ends
    /// (`OwnerRouteLegRouter.candidates`), on the walking graph and index this session keeps for its
    /// road work: no second copy of the area is parsed, no areas are joined, and no road closed to people
    /// on foot is opened. An area whose own box holds both ends is tried before one that only comes near
    /// them (a denser area next door can reach within the margin with no path near either end), and the
    /// next one is tried when the first gives no path, as a drawn leg tries two (`OwnerRouteLegRouter.leg`).
    /// Nil when no area holds both ends, their roads cannot be read, or no path open on foot comes within
    /// `OwnerRouteLegRouter.reach` of each end. Throws only when cancelled.
    public func estimateWalkPath(from: GeoCoordinate, to: GeoCoordinate) throws -> [GeoCoordinate]? {
        let pair = RecallEstimateOnLine.WalkPair(from: from, to: to, start: .distantPast, end: .distantFuture)
        return try estimateWalks([pair], judgingGround: false)[pair]?.path
    }
    /// How many stored areas one walk between two readings is looked for in.
    static let estimateWalkAreaTries = 2

    /// What is looked for between the readings of `pair` (`estimateWalks`). Throws only when cancelled.
    public func estimateWalk(_ pair: RecallEstimateOnLine.WalkPair) throws -> RecallEstimateOnLine.WalkSearch {
        try estimateWalks([pair])[pair] ?? .init(path: nil)
    }

    /// What is looked for between the readings of each of `pairs` (`RecallEstimateOnLine.WalkSearch`): the
    /// walking path (as `estimateWalkPath` finds it), and, where there is none or it is no line for the pair's
    /// photos, which points of the straight line between the readings lie farther than
    /// `RecallEstimateOnLine.offWayMeters` from every way open on foot, judged in the most detailed area of
    /// streets whose own box holds both readings. The ground is not judged where no such area can be read,
    /// or where a reading itself lies off every way (a square, a beach the area does not map): there no way
    /// speaks for it.
    /// The pairs are taken area by area, so an area is read once for all of them rather than once for each
    /// pair that turns to it after another. Throws only when cancelled, with nothing kept.
    public func estimateWalks(_ pairs: [RecallEstimateOnLine.WalkPair],
        judgingGround: Bool = true) throws -> [RecallEstimateOnLine.WalkPair: RecallEstimateOnLine.WalkSearch] {
        try Task.checkCancellation()
        var trace = SnapshotStepTrace("estimatewalks")
        var unique: [RecallEstimateOnLine.WalkPair] = [], seen = Set<RecallEstimateOnLine.WalkPair>()
        for pair in pairs where seen.insert(pair).inserted { unique.append(pair) }
        guard let areas = try? ownerRouteAreas(), let datasets = try? networkDatasets() else {
            return Dictionary(uniqueKeysWithValues: unique.map { ($0, .init(path: nil)) })
        }
        func holds(_ area: OwnerRouteArea, _ pair: RecallEstimateOnLine.WalkPair) -> Bool {
            area.extent.contains(pair.from, marginMeters: 0) && area.extent.contains(pair.to, marginMeters: 0)
        }
        var tries: [RecallEstimateOnLine.WalkPair: [OwnerRouteArea]] = [:], ground: [RecallEstimateOnLine.WalkPair: OwnerRouteArea] = [:]
        for pair in unique {
            let candidates = OwnerRouteLegRouter.candidates(areas, from: pair.from, to: pair.to, mode: .walking)
            let holding = candidates.filter { holds($0, pair) }
            tries[pair] = Array((holding + candidates.filter { area in !holding.contains { $0.id == area.id } }).prefix(Self.estimateWalkAreaTries))
            ground[pair] = holding.first { !$0.includesTransportWays }
        }
        /// The pairs by the area each is taken in, the areas in the order their first pair comes.
        func byArea(_ list: [RecallEstimateOnLine.WalkPair], _ area: (RecallEstimateOnLine.WalkPair) -> OwnerRouteArea?)
            -> [(area: OwnerRouteArea, pairs: [RecallEstimateOnLine.WalkPair])] {
            var groups: [(area: OwnerRouteArea, pairs: [RecallEstimateOnLine.WalkPair])] = [], at: [UUID: Int] = [:]
            for pair in list {
                guard let chosen = area(pair) else { continue }
                if let position = at[chosen.id] { groups[position].pairs.append(pair) }
                else { at[chosen.id] = groups.count; groups.append((chosen, [pair])) }
            }
            return groups
        }
        trace.step("areas for \(unique.count) pairs")
        var paths: [RecallEstimateOnLine.WalkPair: [GeoCoordinate]] = [:]
        var waiting = unique
        var indexMs = 0.0, indexes = 0
        for attempt in 0..<Self.estimateWalkAreaTries {
            for group in byArea(waiting, { tries[$0].flatMap { attempt < $0.count ? $0[attempt] : nil } }) {
                try Task.checkCancellation()
                let began = DispatchTime.now().uptimeNanoseconds
                let built = estimateWalkIndex(group.area, datasets: datasets)
                indexMs += Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6; indexes += 1
                guard let index = built else { continue }
                for pair in group.pairs {
                    try Task.checkCancellation()
                    guard let navigator = try? index.sharedNavigator(),
                          let path = try? OwnerRouteLegRouter.route(from: pair.from, to: pair.to, mode: .walking, index: index, navigator: navigator, widest: false),
                          path.first == pair.from, path.last == pair.to else { continue }
                    paths[pair] = path
                }
            }
            waiting = waiting.filter { paths[$0] == nil }
        }
        trace.step("routes found \(paths.count): walking indexes \(indexes) took \(Int(indexMs)) ms")
        var offWays: [RecallEstimateOnLine.WalkPair: [Bool]] = [:]
        if judgingGround {
            let judged = unique.filter { pair in paths[pair].map { RecallEstimateOnLine.walkLine(pair, path: $0) == nil } ?? true }
            for group in byArea(judged, { ground[$0] }) {
                try Task.checkCancellation()
                guard let index = estimateWalkIndex(group.area, datasets: datasets) else { continue }
                for pair in group.pairs where index.reachesWay(pair.from, within: RecallEstimateOnLine.endToleranceMeters)
                    && index.reachesWay(pair.to, within: RecallEstimateOnLine.endToleranceMeters) {
                    offWays[pair] = RecallEstimateOnLine.groundPoints(pair).map { !index.reachesWay($0, within: RecallEstimateOnLine.offWayMeters) }
                }
            }
        }
        return Dictionary(uniqueKeysWithValues: unique.map { ($0, .init(path: paths[$0], offWays: offWays[$0] ?? [])) })
    }

    /// The walking index of `area`: the one this session holds when its bytes were already checked in this
    /// library state, else read, checked and built (`network(source:)`, `roadSnapIndex`). Nil when it cannot be read.
    private func estimateWalkIndex(_ area: OwnerRouteArea, datasets: [NetworkDataset]) -> NetworkSnapper.Index? {
        guard let source = datasets.first(where: { $0.id == area.id }) else { return nil }
        let key = RetainedRoadNetworkKey(source)
        if let cache = networkSnapCache, cache.key == key, let index = cache.indices[.walking], bytesAlreadyVerified(key) { return index }
        guard let graph = try? network(source: source) else { return nil }
        return try? roadSnapIndex(source: source, graph: graph, mode: .walking)
    }

    /// Takes the road areas the library still lacks around legs the owner drew that no stored area
    /// joined, as a road the owner gave a move is: whatever the pace, between the leg's two clicks
    /// (`OpenStreetMapAreas.Hop.ownerRoad`), streets near them and main roads along a longer leg.
    /// Only what `source` allows is asked; the drawing passes the offline map and the hosted road pack
    /// without the public server, so no area box is sent anywhere. An area already answered is not asked for again.
    public func fetchOpenStreetMapAreas(alongDrawnLegs legs: [(from: GeoCoordinate, to: GeoCoordinate, mode: TravelMode)],
                                        source: OpenStreetMapAreaSource) async throws -> OpenStreetMapFetchResult {
        let datasets = try networkDatasets()
        let requests = try openStreetMapAreaRequests().filter { $0.datasetID.map(Set(datasets.map(\.id)).contains) ?? true }
        let covered = openStreetMapAreaCoverage(datasets: datasets, requests: requests)
        // The time a leg took is not known; a pace for its mode only decides whether rail and main roads are
        // asked for too, as they are for any leg longer than a short walk.
        let hops = legs.map { leg in
            let pace = leg.mode == .road ? 14.0 : leg.mode == .cycling ? 4.5 : 1.4
            return OpenStreetMapAreas.Hop(from: leg.from, to: leg.to, seconds: max(1, GeoMath.distance(leg.from, leg.to) / pace), ownerRoad: true)
        }
        let places = OpenStreetMapAreas.areas(for: hops, alreadyCovered: covered)
        guard !places.isEmpty else { return .init() }
        return try await fetchOpenStreetMapAreas(places, source: source)
    }

    public func recallOwnerRouteHistory(tripID: UUID) throws -> [RecallOwnerRoute] {
        try database.entities(RecallOwnerRoute.entityKind, tripID: tripID, as: RecallOwnerRoute.self)
    }

    /// The owner routes the maps draw now, each with the time it stands for: from its start photo's time
    /// to its end photo's, as the photos' clocks are now. A route whose photos left the trip, lost their
    /// time or are now in the wrong order is left out without an error, so it never hides another route.
    /// Where two overlap, the newer one is drawn.
    public func activeRecallOwnerRoutes(workspace: TripWorkspace) throws -> [(route: RecallOwnerRoute, interval: DateInterval)] {
        guard !workspace.isHistorical else { return [] }
        let history = try recallOwnerRouteHistory(tripID: workspace.revision.trip.id)
        return Self.activeOwnerRoutes(history, photos: workspace.photos)
    }

    static func activeOwnerRoutes(_ history: [RecallOwnerRoute], photos: [TripPhotoMoment]) -> [(route: RecallOwnerRoute, interval: DateInterval)] {
        var latest: [UUID: RecallOwnerRoute] = [:]
        for revision in history { latest[revision.routeID] = revision }
        let times = Dictionary(photos.compactMap { photo in photo.time.map { (photo.photoID, $0) } }, uniquingKeysWith: { first, _ in first })
        var chosen: [(route: RecallOwnerRoute, interval: DateInterval)] = []
        for route in latest.values.sorted(by: { ($0.createdAt, $0.id.uuidString) > ($1.createdAt, $1.id.uuidString) }) {
            guard !route.isRetracted, route.method == RecallOwnerRoute.methodVersion, (try? route.validate()) != nil,
                  let start = times[route.startPhotoID], let end = times[route.endPhotoID], start < end else { continue }
            let interval = DateInterval(start: start, end: end)
            guard !chosen.contains(where: { $0.interval.start < end && $0.interval.end > start }) else { continue }
            chosen.append((route, interval))
        }
        return chosen.sorted { $0.interval.start < $1.interval.start }
    }

    /// Saves what the owner drew as a new revision, exactly as it was shown: nothing is routed again.
    /// Every other owner route of the trip whose time it overlaps is retracted first (appended too).
    /// - Parameters:
    ///   - routeID: the route being edited; nil for a new one.
    ///   - day: the trip day the route is drawn on, as the app's day strip shows it (the photos' local
    ///     date); both photos must lie in it. Without it the trip's own days are used.
    @discardableResult public func saveRecallOwnerRoute(tripID: UUID, startPhotoID: UUID, endPhotoID: UUID, waypoints: [GeoCoordinate],
        legs: [RecallOwnerRoute.Leg], editing routeID: UUID? = nil, day: DateInterval? = nil) throws -> RecallOwnerRoute {
        func refused(_ message: String) -> LibraryError { .temporal(String(localized: "직접 그린 경로를 저장할 수 없습니다. \(String(describing: message))")) }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let history = try recallOwnerRouteHistory(tripID: tripID)
            let previous = routeID.flatMap { id in history.last { $0.routeID == id } }
            guard routeID == nil || previous != nil else { throw refused(String(localized: "고치던 경로를 찾을 수 없습니다.")) }
            let value = RecallOwnerRoute(routeID: routeID ?? UUID(), tripID: tripID, startPhotoID: startPhotoID, endPhotoID: endPhotoID,
                waypoints: waypoints, legs: RecallOwnerRoute.simplified(legs), supersedesID: previous?.id)
            try value.validate()
            let workspace = try tripWorkspace(tripID: tripID)
            guard !workspace.isHistorical else { throw refused(String(localized: "지난 여행 기록에는 경로를 그릴 수 없습니다.")) }
            guard let start = workspace.photos.first(where: { $0.photoID == startPhotoID })?.time,
                  let end = workspace.photos.first(where: { $0.photoID == endPhotoID })?.time else {
                throw refused(String(localized: "출발·도착 사진이 이 여행에 없거나 촬영 시각이 없습니다."))
            }
            guard start < end else { throw refused(String(localized: "도착 사진이 출발 사진보다 먼저 찍혔습니다.")) }
            // One day's route: the maps draw a route of one day; a later day is drawn on its own.
            let oneDay: Bool
            if let day { oneDay = day.start <= start && end < day.end }
            else if let days = try? TripRecallDay.days(for: workspace.revision.trip), let first = TripRecallDay.index(containing: start, in: days) {
                oneDay = TripRecallDay.index(containing: end, in: days) == first
            } else { oneDay = true }
            guard oneDay, end.timeIntervalSince(start) <= 36 * 3600 else { throw refused(String(localized: "하루 안의 두 사진 사이에만 그릴 수 있습니다.")) }
            let areas = Dictionary(try ownerRouteAreas().map { ($0.id, $0.digest) }, uniquingKeysWith: { first, _ in first })
            for leg in value.legs where leg.basis == .roads {
                guard let id = leg.datasetID, areas[id] == leg.datasetDigest else { throw refused(String(localized: "길을 찾은 도로 자료가 바뀌었습니다. 해당 구간을 다시 그려주세요.")) }
            }
            for other in Self.activeOwnerRoutes(history, photos: workspace.photos)
            where other.route.routeID != value.routeID && other.interval.start < end && other.interval.end > start {
                let retraction = other.route.revision(supersedes: other.route.id, retracted: true)
                try database.insert(retraction, id: retraction.id, kind: RecallOwnerRoute.entityKind)
            }
            try database.insert(value, id: value.id, kind: RecallOwnerRoute.entityKind)
            try Task.checkCancellation(); try database.execute("COMMIT")
            return value
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// Hands the route's time back to the automatic lines. Appended; nothing is deleted.
    @discardableResult public func retractRecallOwnerRoute(routeID: UUID) throws -> RecallOwnerRoute {
        try appendOwnerRouteRevision(routeID: routeID) { latest, _ in
            guard !latest.isRetracted else { return nil }
            return latest.revision(supersedes: latest.id, retracted: true)
        }
    }

    /// Draws a revision again: a copy of its content is appended as the newest revision of its chain.
    /// Another drawn route over the same time gives way to it, by an appended retraction, so the route
    /// put back is the one drawn there.
    @discardableResult public func restoreRecallOwnerRoute(revisionID: UUID) throws -> RecallOwnerRoute {
        guard let old = try database.entities(RecallOwnerRoute.entityKind, as: RecallOwnerRoute.self).first(where: { $0.id == revisionID }),
              !old.isRetracted else { throw LibraryError.temporal(String(localized: "되살릴 직접 그린 경로를 찾을 수 없습니다.")) }
        return try appendOwnerRouteRevision(routeID: old.routeID, restoring: true) { latest, _ in old.revision(supersedes: latest.id, retracted: false) }
    }

    /// Draws a retracted route again as it was last drawn: its newest revision that was not a retraction.
    @discardableResult public func restoreRecallOwnerRoute(routeID: UUID) throws -> RecallOwnerRoute {
        try appendOwnerRouteRevision(routeID: routeID, restoring: true) { latest, all in
            guard latest.isRetracted, let drawn = all.last(where: { $0.routeID == routeID && !$0.isRetracted }) else { return nil }
            return drawn.revision(supersedes: latest.id, retracted: false)
        }
    }

    private func appendOwnerRouteRevision(routeID: UUID, restoring: Bool = false,
                                          _ make: (RecallOwnerRoute, [RecallOwnerRoute]) -> RecallOwnerRoute?) throws -> RecallOwnerRoute {
        try database.execute("BEGIN IMMEDIATE")
        do {
            let all = try database.entities(RecallOwnerRoute.entityKind, as: RecallOwnerRoute.self)
            guard let latest = all.last(where: { $0.routeID == routeID }) else { throw LibraryError.temporal(String(localized: "직접 그린 경로를 찾을 수 없습니다.")) }
            guard let value = make(latest, all) else { try database.execute("COMMIT"); return latest }
            if restoring {
                let workspace = try tripWorkspace(tripID: value.tripID)
                let times = Dictionary(workspace.photos.compactMap { photo in photo.time.map { (photo.photoID, $0) } }, uniquingKeysWith: { first, _ in first })
                if !workspace.isHistorical, let start = times[value.startPhotoID], let end = times[value.endPhotoID], start < end {
                    let history = all.filter { $0.tripID == value.tripID }
                    for other in Self.activeOwnerRoutes(history, photos: workspace.photos)
                    where other.route.routeID != routeID && other.interval.start < end && other.interval.end > start {
                        let retraction = other.route.revision(supersedes: other.route.id, retracted: true)
                        try database.insert(retraction, id: retraction.id, kind: RecallOwnerRoute.entityKind)
                    }
                }
            }
            try database.insert(value, id: value.id, kind: RecallOwnerRoute.entityKind)
            try Task.checkCancellation(); try database.execute("COMMIT")
            return value
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// The earlier hand-drawn or pinned route that stands for a move now, if any: "자동 경로로 되돌리기"
    /// on that move retracts it (appended, as `retractRecallPinnedRoute` does). One saved for another
    /// move of the same analysis counts when its move shares time with `start...end`.
    public func activeRecallPinnedRouteID(tripID: UUID, movementID: UUID, start: Date? = nil, end: Date? = nil) throws -> UUID? {
        let workspace = try tripWorkspace(tripID: tripID)
        let movements = Dictionary((workspace.analysis?.movements ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return try activeRecallPinnedRoutes(workspace: workspace).last { record in
            if record.movementID == movementID { return true }
            guard let start, let end, let move = movements[record.movementID] else { return false }
            return move.start < end && move.end > start
        }?.id
    }

    /// The map source of one owner route: one part per leg, in order. A leg no road joined stays an
    /// unknown part with its straight link, which the maps draw as an unconfirmed connection.
    func ownerJournalRoute(_ route: RecallOwnerRoute, interval: DateInterval, analysisID: UUID) -> JournalRouteSource {
        let routed = route.legs.contains { $0.basis == .roads }
        let osm = "https://www.openstreetmap.org/copyright"
        var digests: [String: String] = [:]
        for leg in route.legs { if let id = leg.datasetID, let digest = leg.datasetDigest { digests[id.uuidString] = digest } }
        let notes = ["사용자가 지도에서 직접 그린 경로입니다. 구간별 시각과 실제 이동은 확인되지 않았습니다.",
                     "직접 그린 경로 이력: \(route.routeID) · \(route.id)", "원래 위치 기록과 자동 경로는 보존됩니다."]
        var source = JournalRouteSource(kind: .pinnedConstraint, proposalID: route.routeID, reviewID: route.id, analysisID: analysisID,
            title: RecallOwnerRoute.title, start: interval.start, end: interval.end,
            // A road leg's off-road end (a photo inside an airport, a point on the water) is its own unknown part.
            parts: route.legs.flatMap { leg in
                leg.pieces.map { piece in
                    guard piece.onRoad || leg.basis != .roads else {
                        return JournalRoutePart(mode: leg.mode.rawValue, geometry: piece.geometry, state: .unknown, notes: ["도로가 닿지 않는 곳까지 이은 직선"])
                    }
                    return JournalRoutePart(mode: leg.mode.rawValue, geometry: piece.geometry, state: leg.basis == .unrouted ? .unknown : .inferred,
                        notes: leg.basis == .roads ? ["보관한 도로 자료에서 찾은 길"] : leg.basis == .straight ? ["사용자가 직선으로 그림"] : ["이어진 길을 찾지 못한 구간"])
                }
            },
            sourceDigests: digests, observationIDs: [], attribution: "사용자 직접 입력" + (routed ? " · © OpenStreetMap contributors · ODbL" : ""),
            licenseURL: routed ? osm : nil, reason: RecallOwnerRoute.reason, notes: notes)
        source.ownerRouteID = route.routeID
        return source
    }
}
