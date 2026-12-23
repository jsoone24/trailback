import Foundation

/// What the routing steps read again and again for an unchanged library: a trip's workspace and the
/// location records it is made from, the road datasets, the hops a trip's plan routes. Each is kept with
/// the library state it was read in (`Database.CacheStamp`) and given again only while that state holds:
/// any write of this connection (other than adding a road proposal or an answered map area, which none
/// of them reads), a ROLLBACK, or a commit of another connection reads it afresh.
struct RoutingMemo {
    struct Entry<Key: Equatable, Value> {
        let key: Key
        let stamp: Database.CacheStamp
        let value: Value
    }
    struct WorkspaceKey: Equatable { let tripID: UUID; let analysisID: UUID? }
    /// Which workspace a read made from one was made from: the trip revision and the analysis in it.
    struct WorkspaceIdentity: Equatable {
        let revisionID: UUID, analysisID: UUID?, analysisSignature: String?, isAnalysisStale: Bool
        init(_ workspace: TripWorkspace) {
            revisionID = workspace.revision.id; analysisID = workspace.analysis?.id
            analysisSignature = workspace.analysis?.inputSignature; isAnalysisStale = workspace.isAnalysisStale
        }
    }
    var temporal: Entry<Bool, TemporalSnapshot>?
    var temporalWithPhotos: Entry<Bool, TemporalSnapshot>?
    /// The evidence of one trip: every record, and the points of the trip's own sources only.
    var tripTemporal: Entry<Set<UUID>, TemporalSnapshot>?
    var workspace: Entry<WorkspaceKey, TripWorkspace>?
    /// Every photo record of the library, decoded once for all the trips opened in turn.
    var photos: Entry<Bool, [PhotoRecord]>?
    var datasets: Entry<Int, [NetworkDataset]>?
    /// The newest saved analysis of a trip's revisions (`latestTripAnalysis`): a 5 MB record for a long trip, decoded once while the library stays as it is.
    var analysis: Entry<Set<UUID>, TripAnalysis?>?
    /// The model's scene readings of every photo (`photoScenes`); a new reading changes the library state, so it is read afresh.
    var scenes: Entry<Bool, [UUID: String]>?
    /// The same readings of some photos only (a trip's), read without every other photo's.
    var someScenes: Entry<Set<UUID>, [UUID: String]>?
    /// The reading of every flight screen (`flightScreenReadings`); a new reading changes the library state.
    var flightScreens: Entry<Bool, [UUID: FlightScreenReading]>?
    /// A trip's train rides as `recallRailLines` reads them; the open trip and its road plan ask for them in turn.
    var railLines: Entry<UUID, [RecallRailLine]>?
    var permitted: Entry<WorkspaceIdentity, Set<String>>?
    var trusted: Entry<UUID, Set<UUID>>?
    var constraints: Entry<WorkspaceIdentity, PhotoTrackRouteConstraints>?
    /// What the photo stays were read from besides the library: whether photo content counts and the kept features' file.
    struct StaysKey: Equatable { let workspace: WorkspaceIdentity; let usesContent: Bool; let features: SharedPhotoFeatureStore.Key? }
    var stays: Entry<StaysKey, [RecallPhotoStays.Stay]>?
    /// One trip's routing snapshot and the last row it had read (`routingSnapshot(tripID:analysisID:)`).
    struct TripRouting { let stamp: Database.CacheStamp; let tripID: UUID; let analysisID: UUID?; let lastRowID: Int64; let snapshot: RoutingSnapshot }
    var tripRouting: TripRouting?
    /// How many times each kept read was read from the library, by slot.
    var reads: [PartialKeyPath<RoutingMemo>: Int] = [:]
    /// Road datasets whose kept bytes were found to match their digest, and the state they were read in.
    var verifiedBytes: [RetainedRoadNetworkKey: Database.CacheStamp] = [:]
    /// The areas the railways of a trip's lines were looked for in (`railwayPath`), the one used longest ago let go of
    /// first, within the nodes the road store holds ahead. One stands only while its bytes' check does.
    var railAreas = RailAreaCache()
}

struct RailAreaCache {
    private(set) var graphs: [RetainedRoadNetworkKey: RoadNetwork] = [:]
    private var order: [RetainedRoadNetworkKey] = []
    private var nodes = 0
    mutating func use(_ key: RetainedRoadNetworkKey) -> RoadNetwork? {
        guard let graph = graphs[key] else { return nil }
        if order.last != key { order.removeAll { $0 == key }; order.append(key) }
        return graph
    }
    mutating func keep(_ key: RetainedRoadNetworkKey, _ graph: RoadNetwork, limit: Int) {
        guard graph.nodes.count <= limit, graphs[key] == nil else { return }
        while nodes + graph.nodes.count > limit, let oldest = order.first {
            order.removeFirst(); nodes -= graphs.removeValue(forKey: oldest)?.nodes.count ?? 0
        }
        graphs[key] = graph; order.append(key); nodes += graph.nodes.count
    }
}

extension LibrarySession {
    /// `build`'s answer, kept for `key` while the library stays as it was. `same` compares a kept answer
    /// with a fresh one under `RoutingTuning.verifies`.
    /// `ignoringReadings`: `build` reads none of the model's readings of photos, so adding one leaves the answer standing.
    func remembered<Key: Equatable, Value>(_ slot: WritableKeyPath<RoutingMemo, RoutingMemo.Entry<Key, Value>?>, key: Key, ignoringReadings: Bool = false,
                                           same: (Value, Value) -> Bool, _ build: () throws -> Value) throws -> Value {
        guard RoutingTuning.keepsReads, let before = try? database.cacheStamp(ignoringReadings: ignoringReadings) else { return try build() }
        if let entry = routingMemo[keyPath: slot], entry.key == key, entry.stamp == before {
            if RoutingTuning.verifies {
                let fresh = try build()
                precondition(same(fresh, entry.value), "A kept routing read (\(slot)) differs from the library")
            }
            return entry.value
        }
        routingMemo[keyPath: slot] = nil
        routingMemo.reads[slot, default: 0] += 1
        let value = try build()
        // Kept only when nothing changed while it was read.
        if let after = try? database.cacheStamp(ignoringReadings: ignoringReadings), after == before { routingMemo[keyPath: slot] = .init(key: key, stamp: before, value: value) }
        return value
    }

    /// Lets go of every kept routing read.
    func forgetRoutingReads() { let reads = routingMemo.reads; routingMemo = RoutingMemo(); routingMemo.reads = reads }

    /// The library's photo records as `Database.photos()` reads them: the same for every trip opened while the library stays as it is.
    func keptPhotos() throws -> [PhotoRecord] {
        try remembered(\.photos, key: true, ignoringReadings: true, same: ==) { try database.photos() }
    }

    /// `Database.latestTripAnalysis(revisionIDs:)`, kept while the library stays as it is (a model's reading of a photo does not change it).
    func keptLatestTripAnalysis(revisionIDs: Set<UUID>) throws -> TripAnalysis? {
        try remembered(\.analysis, key: revisionIDs, ignoringReadings: true, same: ==) { try database.latestTripAnalysis(revisionIDs: revisionIDs) }
    }

    /// The road datasets as `networkDatasets()` reads them.
    func keptNetworkDatasets() throws -> [NetworkDataset] {
        try remembered(\.datasets, key: 0, ignoringReadings: true, same: ==) { try readNetworkDatasets() }
    }

    /// The hops the trip's road plan routes now (`RecallRoadRoutingPlan` over `workspace` with the modes
    /// the owner accepted), by task id. `workspace` must be the trip's current workspace.
    func permittedRecallRoadTasks(workspace: TripWorkspace) throws -> Set<String> {
        let read = {
            Set(try self.recallRoadRoutingPlan(workspace: workspace).tasks.map(\.id))
        }
        guard !workspace.isHistorical else { return try read() }
        return try remembered(\.permitted, key: .init(workspace), same: ==, read)
    }

    /// `PhotoTrackRouteConstraints` over the trip's current workspace.
    func photoTrackConstraints(workspace: TripWorkspace) throws -> PhotoTrackRouteConstraints {
        let read = { try PhotoTrackRouteConstraints(observations: workspace.observations) }
        guard !workspace.isHistorical else { return try read() }
        return try remembered(\.constraints, key: .init(workspace), ignoringReadings: true, same: { _, _ in true }, read)
    }

    /// Whether these bytes of a dataset were already found to match its digest in this library state.
    func bytesAlreadyVerified(_ key: RetainedRoadNetworkKey) -> Bool {
        guard RoutingTuning.keepsReads, !RoutingTuning.verifies, let stamp = routingMemo.verifiedBytes[key] else { return false }
        return (try? database.networkBytesStamp()) == stamp
    }
    /// A photo's scene or other reading written since leaves the check standing: it changes no road bytes.
    func noteBytesVerified(_ key: RetainedRoadNetworkKey) {
        guard RoutingTuning.keepsReads, let stamp = try? database.networkBytesStamp() else { return }
        if routingMemo.verifiedBytes.count >= 8_192 { routingMemo.verifiedBytes.removeAll() }
        routingMemo.verifiedBytes[key] = stamp
    }
}
