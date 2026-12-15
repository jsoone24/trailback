import Foundation

/// Where a calculation's place questions (the name of a spot, the landmarks to visit, the airports
/// around a trip) are answered from: the place store on this Mac when it opens; else the hosted place
/// pack, by the rule the hosted road pack follows. The pack is used only when no store opened, no drive
/// that may hold one is still unanswered or refused, fetching from the internet is on in Settings, and
/// a place pack is hosted at all (`HostedPlacePackHost`).
///
/// A pack answers places and airports only. Whoever reads stops or lines takes `store` (the store
/// file), never the pack's store; the readers of stops and lines also turn a pack away themselves
/// (`OfflinePlaceStore.forTransit`).
///
/// Nothing here shows or throws for a host that cannot be reached: what could not be fetched is simply
/// not kept, a question that reaches it is not answered (never answered "none"), and the next
/// calculation fetches what is still missing.
public struct PlaceStoreSource: Sendable {
    /// The place store on this Mac, when it opened.
    public var store: OfflinePlaceStore?
    /// Why no store is in hand though one may be there (the drive has not answered, or was refused).
    public var block: OfflineStoreAccess.Block?
    /// The hosted place pack to fetch from; nil whenever `store` or `block` is not, with fetching off
    /// in Settings, and while no pack is hosted.
    public var pack: HostedPlacePackClient?
    /// The languages names are fetched and read in (`AppLanguage.placePackLanguages`): the same for
    /// every fetch and every read of one source, since a pack's reader reads the names of each
    /// language it was opened with.
    public var languages: [String]

    public init(store: OfflinePlaceStore?, block: OfflineStoreAccess.Block? = nil, pack: HostedPlacePackClient? = nil,
                languages: [String] = AppLanguage.placePackLanguages) {
        self.store = store; self.block = block; self.pack = pack; self.languages = languages
    }

    /// The source for what opening the place store came to. `allowsInternet` is the one switch in
    /// Settings (`OfflineRoadStore.publicServerKey`); `hosted` is nil while no place pack is hosted.
    public static func current(_ access: OfflineStoreAccess.Resolution<OfflinePlaceStore>, allowsInternet: Bool,
                               hosted: HostedPlacePackClient? = .hosted, languages: [String] = AppLanguage.placePackLanguages) -> PlaceStoreSource {
        let fetches = access.store == nil && access.block == nil && allowsInternet
        return PlaceStoreSource(store: access.store, block: access.block, pack: fetches ? hosted : nil, languages: languages)
    }

    /// `current` with the switch as Settings have it.
    public static func current(_ access: OfflineStoreAccess.Resolution<OfflinePlaceStore>, _ defaults: UserDefaults = .standard,
                               hosted: HostedPlacePackClient? = .hosted) -> PlaceStoreSource {
        current(access, allowsInternet: OpenStreetMapAreaSource.allowsInternet(defaults), hosted: hosted)
    }

    /// `current`, opening the place store through the opener every place question shares and waiting
    /// on its drive for `limit` only. Nothing is asked of any host here.
    public static func currentWithin(_ limit: Duration = OfflineStoreAccess.patience, _ defaults: UserDefaults = .standard,
                                     opener: OfflinePlaceStoreOpener = .shared, hosted: HostedPlacePackClient? = .hosted) async -> PlaceStoreSource {
        let allows = OpenStreetMapAreaSource.allowsInternet(defaults)
        return current(await opener.access(within: limit), allowsInternet: allows, hosted: hosted)
    }

    /// Whether place questions can be asked at all in this calculation: known before anything is
    /// fetched, so the count of a calculation's steps holds from its start.
    public var answers: Bool { store != nil || pack != nil }

    /// The store that answers without asking any host: the store file, else the pack's chunks kept on
    /// this Mac by earlier calculations. For readers nobody started (idle work), which never fetch.
    public var kept: OfflinePlaceStore? { store ?? pack?.store(languages: languages) }

    /// A store to ask, and whether everything the asks read is in hand.
    public struct Prepared: Sendable {
        public var store: OfflinePlaceStore?
        /// False when something the asks read could not be fetched: the questions that reach it are not
        /// answered, and what the library kept from an earlier calculation stays.
        public var complete: Bool
        public init(store: OfflinePlaceStore?, complete: Bool) { self.store = store; self.complete = complete }
    }

    /// The store to put the asks' questions to. The store file needs nothing. For the pack, what the
    /// asks read is fetched first; the pack's store is given even when some of it could not be had,
    /// since the chunks that are kept still answer their spots. Throws only when cancelled.
    public func prepared(_ asks: [HostedPlacePackClient.Ask]) async throws -> Prepared {
        if let store { return Prepared(store: store, complete: true) }
        guard let pack else { return Prepared(store: nil, complete: false) }
        let complete = try await pack.prepare(asks, languages: languages)
        return Prepared(store: pack.store(languages: languages), complete: complete)
    }

    /// `prepared` for everything a trip's calculation asks about places (`LibrarySession.placePackAsks`).
    /// With the store file, or with neither, the library is not read.
    public func prepared(for tripID: UUID, in session: LibrarySession, extra: [GeoCoordinate] = []) async throws -> Prepared {
        guard store == nil, pack != nil else { return try await prepared([]) }
        return try await prepared(try await session.placePackAsks(tripID: tripID, extra: extra))
    }

    /// The place steps of a calculation in their order, for a run with no screen (the command-line
    /// check): what the trip's questions read is fetched, then its airports are collected, its spots
    /// named and its landmark visits worked out. Whether everything asked for was in hand. Throws for
    /// the library or when cancelled, never for a host.
    @discardableResult public func fill(tripID: UUID, in session: LibrarySession) async throws -> Bool {
        let asked = try await prepared(for: tripID, in: session)
        _ = try await session.collectOfflineAirports(tripID: tripID, places: asked.store)
        _ = try await session.nameOfflinePlaces(tripID: tripID, places: asked.store)
        _ = try await session.recognizeLandmarkVisits(tripID: tripID, places: asked.store)
        return asked.complete
    }

    /// The store to name one spot with, for a click on the map: the store file; else the pack, after
    /// fetching what that spot's name reads, waited for `limit` at most. After the limit the kept
    /// chunks answer if they can, and a spot they cannot name is left without a name; the fetch itself
    /// goes on to its end, so that on a slow line the next click finds the pack's directory and this
    /// spot's chunks kept, where giving it up would start the same download over at every click. A
    /// click that is itself given up (the caller's task is cancelled) gives up its fetch too.
    public func naming(_ point: GeoCoordinate, within limit: Duration) async -> OfflinePlaceStore? {
        if let store { return store }
        guard let pack else { return nil }
        let languages = languages
        let fetch = Task { _ = try? await pack.prepare(Self.nameAsks([point]), languages: languages) }
        // Whichever comes first, the fetch's end or the limit, ends the wait.
        let waited = Waited()
        let limiter = Task { try? await Task.sleep(for: limit); waited.end() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                waited.begin(continuation)
                Task { await fetch.value; waited.end() }
            }
        } onCancel: { fetch.cancel() }
        limiter.cancel()
        return pack.store(languages: languages)
    }

    /// A wait that the first of several ends, once.
    private final class Waited: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        private var ended = false
        func begin(_ continuation: CheckedContinuation<Void, Never>) {
            let over = lock.withLock { () -> Bool in
                if !ended { self.continuation = continuation }
                return ended
            }
            if over { continuation.resume() }
        }
        func end() {
            let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                ended = true
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume()
        }
    }

    /// What naming spots reads from a pack, as `OfflinePlaceStore.Reader.placeName` asks its rows: the
    /// landmarks, squares and parks and the airports at each spot, the areas' outlines that reach it
    /// (`boundarySlack` around it), and the settlements around it as far as the city whose outline holds it
    /// is looked for (`ownerReach`), which is farther than any settlement's own reach.
    public static func nameAsks(_ spots: [GeoCoordinate]) -> [HostedPlacePackClient.Ask] {
        var here: [E7Box] = [], near: [E7Box] = [], around: [E7Box] = []
        for spot in spots {
            let point = E7Point(latitude: spot.latitude, longitude: spot.longitude)
            here.append(E7Box(south: Int64(point.lat), west: Int64(point.lon), north: Int64(point.lat), east: Int64(point.lon)))
            near.append(OfflinePlaceGeometry.box(around: point, metres: OfflinePlaceStore.Reader.boundarySlack))
            around.append(OfflinePlaceGeometry.box(around: point, metres: OfflinePlaceStore.Reader.ownerReach))
        }
        let outlines = HostedPlacePack.groups(for: OfflinePlaceStore.Reader.areaKinds).union(HostedPlacePack.groups(for: OfflinePlaceStore.Reader.outlineKinds))
        return [(here, HostedPlacePack.groups(for: OfflinePlaceStore.Reader.spotKinds).union([.airport])), (near, outlines),
                (around, HostedPlacePack.groups(for: .settlements))]
    }
}

extension LibrarySession {
    /// Everything a trip's calculation asks a hosted place pack, as boxes and the groups of rows each
    /// kind of question reads, taken from what the three readers themselves ask:
    /// - `nameOfflinePlaces`: each ~100 m spot of the trip's photos, stays and `extra`;
    /// - `recognizeLandmarkVisits`: the ~1 km cells around the trip's positions;
    /// - `collectOfflineAirports`: the 0.5° cells around the trip's positions, 50 km out.
    /// Landmarks and airports are kept only when every one of their boxes was answered, so these must
    /// never be fewer than the readers ask.
    public func placePackAsks(tripID: UUID, extra: [GeoCoordinate] = []) throws -> [HostedPlacePackClient.Ask] {
        let workspace = try tripWorkspace(tripID: tripID)
        var asks = PlaceStoreSource.nameAsks(Self.placeNameSpots(workspace, extra: extra).map(\.coordinate))
        if !workspace.isHistorical {
            let positions = try landmarkEvidence(workspace, days: []).samples.map(\.point)
            asks.append((Self.landmarkBoxes(around: positions), HostedPlacePack.groups(for: Self.visitKinds)))
        }
        asks.append((OfflineAirportSet.boxes(around: Self.airportPositions(workspace)), [.airport]))
        return asks
    }
}

extension LibrarySession {
    /// What the library holds about a trip's places after a calculation's place steps, as texts to
    /// print and count: the names of its spots (with their town), the codes of its airports, the
    /// landmarks kept as candidates and the landmarks visited.
    public struct PlacesHeld: Equatable, Sendable {
        public var names: [String], airports: [String], landmarkCandidates: [String], visits: [String]
    }

    public func placesHeld(tripID: UUID) throws -> PlacesHeld {
        PlacesHeld(names: (try offlinePlaceNames(tripID: tripID)?.names.values.map { entry in entry.settlement.map { "\(entry.name) / \($0)" } ?? entry.name } ?? []).sorted(),
                   airports: (try offlineAirportSet(tripID: tripID)?.airports.compactMap { $0.iata ?? $0.icao } ?? []).sorted(),
                   landmarkCandidates: (try landmarkCandidates(tripID: tripID)?.candidates.compactMap(\.names.name) ?? []).sorted(),
                   visits: (try recallLandmarkVisits(tripID: tripID)?.visits.map(\.title) ?? []).sorted())
    }
}

extension OfflinePlaceStore {
    /// The store for a question about stops or public-transport lines: nil for one that holds none (a
    /// hosted pack), so that such a question is not asked at all and what an earlier calculation kept
    /// stays, as when there is no store.
    var forTransit: OfflinePlaceStore? { holdsTransit ? self : nil }
}

extension AppLanguage {
    /// The languages a hosted place pack's names are fetched in: Korean then English for a Korean
    /// reader, English alone for an English one, and a reader of another language's own besides
    /// (`otherPlaceNameLanguages`). The local name comes with the places themselves.
    public static var placePackLanguages: [String] { (isEnglish ? ["en"] : ["ko", "en"]) + otherPlaceNameLanguages }
}

extension HostedPlacePackClient {
    /// Removes every place pack's chunks kept on this Mac for this kind of launch (the hosted pack's,
    /// or a stand-in's): they are fetched again when a trip needs them.
    public static func clearKept() {
        HostedRoadPackCache.clear(HostedRoadPackCache.root(named: HostedPlacePackHost.folderName(standIn: HostedPlacePackHost.launchStandIn != nil)))
    }
}
