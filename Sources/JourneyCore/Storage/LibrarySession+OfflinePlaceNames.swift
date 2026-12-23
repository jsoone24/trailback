import Foundation

/// The names the place store gave a trip's photo spots and stays at its last 다시 계산, kept in the
/// library so that viewing never needs the store. A name is keyed by the ~100 m spot
/// (`OfflinePlaceNameSet.key`, the same key the app's area names use): a landmark or square the spot
/// lies in, else the neighbourhood, district or town around it. It says where the photos were taken;
/// it never claims a visit to a venue.
public struct OfflinePlaceNameSet: Identifiable, Codable, Equatable, Sendable {
    public struct Entry: Codable, Hashable, Sendable {
        /// Korean first, as the store gave it: the name the app keeps and compares.
        public var name: String
        /// The city or town around the spot, for a day's title; Korean first, like `name`.
        public var settlement: String?
        public var storeBuildID: String
        /// Every name the store keeps for the place and its town, so they read in the app's language.
        /// Nil in names kept before they were recorded (`localizeOfflinePlaceNames` adds them).
        public var names: OfflineNames?
        public var settlementNames: OfflineNames?
        public init(name: String, settlement: String?, storeBuildID: String, names: OfflineNames? = nil, settlementNames: OfflineNames? = nil) {
            self.name = name; self.settlement = settlement; self.storeBuildID = storeBuildID
            self.names = names; self.settlementNames = settlementNames
        }
        /// `name` in the app's language.
        public var shownName: String { names?.shown ?? name }
        /// `settlement` in the app's language.
        public var shownSettlement: String? { settlement.map { settlementNames?.shown ?? $0 } }
    }
    /// The area name shown for a spot: the place store's name for it in the app's language
    /// (`OfflineNames.shown`), else the name it was kept by. Nil for a spot the store has not named;
    /// no other source is asked.
    public static func areaName(_ entry: Entry?) -> String? {
        entry.map(\.shownName).flatMap { $0.isEmpty ? nil : $0 }
    }
    /// The spot's own (local) name to read beside its area name (`OfflineNames.original`): nil when the
    /// two are the same name, and for a name kept before every language was recorded.
    public static func areaOriginal(_ entry: Entry?) -> String? {
        areaName(entry).flatMap { entry?.names?.original(beside: $0) }
    }
    public static let version = 1
    public let id: UUID
    public let tripID: UUID
    /// The store of the latest calculation that named anything.
    public let storeBuildID: String
    public let version: Int
    public let names: [String: Entry]

    public init(id: UUID = UUID(), tripID: UUID, storeBuildID: String, names: [String: Entry]) {
        self.id = id; self.tripID = tripID; self.storeBuildID = storeBuildID; self.version = Self.version; self.names = names
    }
    /// A record as stored (its own version), for the hand reader.
    init(id: UUID, tripID: UUID, storeBuildID: String, version: Int, names: [String: Entry]) {
        self.id = id; self.tripID = tripID; self.storeBuildID = storeBuildID; self.version = version; self.names = names
    }

    /// About 100 m: photos of one spot share a name. "%.3f,%.3f" of latitude and longitude.
    public static func key(_ coordinate: GeoCoordinate) -> String {
        String(format: "%.3f,%.3f", coordinate.latitude, coordinate.longitude)
    }

    /// The city or town a day is named by: the one holding most of the day's located photo time, when it
    /// holds at least `share` of it; otherwise nil. Each photo stands for half the time to the photo
    /// before it and half to the one after (each side at most an hour, the photo at least a minute),
    /// so a long afternoon in one town outweighs a burst of photos taken passing through another.
    public static func dayName(_ photos: [(time: Date, settlement: String?)], share: Double = 0.6) -> String? {
        let sorted = photos.sorted { $0.time < $1.time }
        guard !sorted.isEmpty else { return nil }
        var weights: [String: Double] = [:], total = 0.0
        for (index, photo) in sorted.enumerated() {
            let before = index > 0 ? min(3600, photo.time.timeIntervalSince(sorted[index - 1].time)) : 0
            let after = index + 1 < sorted.count ? min(3600, sorted[index + 1].time.timeIntervalSince(photo.time)) : 0
            let weight = max(60, (before + after) / 2)
            total += weight
            if let name = photo.settlement { weights[name, default: 0] += weight }
        }
        guard let best = weights.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }),
              best.value >= share * total else { return nil }
        return best.key
    }
}

extension LibrarySession {
    /// The names the last calculation kept for a trip; nil before one ran with the place store.
    public func offlinePlaceNames(tripID: UUID) throws -> OfflinePlaceNameSet? {
        try database.lastEntity("offlinePlaceNames", tripID: tripID, as: OfflinePlaceNameSet.self)
    }

    /// Every trip's kept names in one table, a later trip's name winning on a spot two trips share.
    public func offlinePlaceNames() throws -> [String: OfflinePlaceNameSet.Entry] {
        var all: [String: OfflinePlaceNameSet.Entry] = [:]
        for set in try database.entities("offlinePlaceNames", as: OfflinePlaceNameSet.self) { all.merge(set.names) { _, new in new } }
        return all
    }

    /// Names every ~100 m spot of the trip's located photos, its stays and `extra` (the photo positions
    /// the app estimated) from the place store, and keeps them in the library. A spot the store was asked
    /// about takes its answer, none included (rules or data may have changed); a spot it was not asked
    /// about (no store, one that stopped answering part way, or one built for another area) keeps the
    /// name it had, and nothing throws.
    @discardableResult public func nameOfflinePlaces(tripID: UUID, places: OfflinePlaceStore?, extra: [GeoCoordinate] = [],
                                                     progress: (@Sendable (Int, Int) -> Void)? = nil) throws -> OfflinePlaceNameSet? {
        var trace = SnapshotStepTrace("placenames")
        let previous = try offlinePlaceNames(tripID: tripID)
        guard let places else { return previous }
        let workspace = try tripWorkspace(tripID: tripID)
        trace.step("kept names, workspace")
        let spots = Self.placeNameSpots(workspace, extra: extra)
        trace.step("spots \(spots.count)")
        var found: [String: OfflinePlaceNameSet.Entry] = [:], answered = Set<String>()
        var done = 0
        progress?(0, spots.count)
        // A few hundred at a time, each chunk on its own connection: what was found before a chunk the
        // store did not answer survives a store unplugged part way, as when they were asked in turn.
        let chunks = stride(from: 0, to: spots.count, by: 200).map { Array(spots[$0..<min(spots.count, $0 + 200)]) }
        let asked = try OfflinePlaceStoreInUse.askInOrder(chunks, of: places) { reader, chunk in
            try chunk.filter { places.covers($0.coordinate) }.map { spot in
                SpotName(key: spot.key, entry: try reader.placeName(at: spot.coordinate).map {
                    OfflinePlaceNameSet.Entry(name: $0.name, settlement: $0.settlement, storeBuildID: places.namesID,
                                              names: $0.names, settlementNames: $0.settlementNames)
                })
            }
        }
        trace.step("store asked (\(chunks.count) chunks)")
        for (chunk, names) in zip(chunks, asked.answers) {
            for name in names {
                answered.insert(name.key)
                if let entry = name.entry { found[name.key] = entry }
            }
            done += chunk.count
            progress?(done, spots.count)
        }
        try Task.checkCancellation()
        guard !answered.isEmpty else { return previous }
        let merged = (previous?.names ?? [:]).filter { !answered.contains($0.key) }.merging(found) { _, new in new }
        if let previous, previous.names == merged { return previous }
        let set = OfflinePlaceNameSet(tripID: tripID, storeBuildID: places.namesID, names: merged)
        try database.execute("BEGIN IMMEDIATE")
        do {
            for old in try database.entities("offlinePlaceNames", as: OfflinePlaceNameSet.self) where old.tripID == tripID {
                try database.execute("DELETE FROM entities WHERE id=? AND kind='offlinePlaceNames'", [.text(old.id.uuidString)])
            }
            try database.insert(set, id: set.id, kind: "offlinePlaceNames")
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return set
    }

    /// Adds the store's names in every language to the trip's kept names that were saved with one name
    /// only, or with another build of the store (one whose names were filled in since, say), so they read
    /// in the app's language; the kept name itself never changes. A spot is asked again at the position
    /// of its first photo or stay (else the middle of its ~100 m key), and an answer that names a different
    /// place than the kept one is left out. A spot the store answered is marked with its build, so it is
    /// not asked again. When the trip's names were kept from another build, its photo and stay spots the
    /// store named nothing at are asked too, and take the name it gives now (an area's, say); once every
    /// spot was answered the trip is marked with this build and they are not asked again. Nothing else
    /// is written when nothing changed; returns how many names changed or were added.
    @discardableResult public func localizeOfflinePlaceNames(tripID: UUID, places: OfflinePlaceStore) throws -> Int {
        guard let previous = try offlinePlaceNames(tripID: tripID) else { return 0 }
        let missing = previous.names.filter { $0.value.names == nil || $0.value.storeBuildID != places.namesID }
        let otherBuild = previous.storeBuildID != places.namesID
        guard !missing.isEmpty || otherBuild else { return 0 }
        let workspace = try tripWorkspace(tripID: tripID)
        let ordered = Self.placeNameSpots(workspace, extra: [])
        let known = Dictionary(ordered.map { ($0.key, $0.coordinate) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let unnamed = otherBuild ? ordered.filter { previous.names[$0.key] == nil && seen.insert($0.key).inserted } : []
        let spots = unnamed + missing.keys.sorted().compactMap { key -> (key: String, coordinate: GeoCoordinate)? in
            if let coordinate = known[key] { return (key, coordinate) }
            let parts = key.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2, let coordinate = try? GeoCoordinate(latitude: parts[0], longitude: parts[1]) else { return nil }
            return (key, coordinate)
        }
        let chunks = stride(from: 0, to: spots.count, by: 200).map { Array(spots[$0..<min(spots.count, $0 + 200)]) }
        let asked = try OfflinePlaceStoreInUse.askInOrder(chunks, of: places) { reader, chunk in
            try chunk.filter { places.covers($0.coordinate) }.map { spot in SpotAnswer(key: spot.key, found: try reader.placeName(at: spot.coordinate)) }
        }
        var names = previous.names, added = 0
        for answer in asked.answers.joined() {
            let key = answer.key
            guard var entry = names[key] else {
                if let found = answer.found {
                    names[key] = OfflinePlaceNameSet.Entry(name: found.name, settlement: found.settlement, storeBuildID: places.namesID,
                                                           names: found.names, settlementNames: found.settlementNames)
                    added += 1
                }
                continue
            }
            let before = entry
            entry.storeBuildID = places.namesID
            // The same place: its kept name is one of the place's names (the store now answers in the first
            // language it has, so a name filled in since is answered instead of the one kept).
            if let found = answer.found, Self.names(found.names, include: entry.name) || found.name == entry.name {
                entry.names = found.names
                if let settlement = entry.settlement, let names = found.settlementNames,
                   Self.names(names, include: settlement) || found.settlement == settlement { entry.settlementNames = names }
            }
            if entry.names != before.names || entry.settlementNames != before.settlementNames { added += 1 }
            names[key] = entry
        }
        try Task.checkCancellation()
        // The trip is marked with this build only when every spot was answered, so one the store did not
        // answer (a drive unplugged part way) is asked again next time.
        let buildID = asked.complete ? places.namesID : previous.storeBuildID
        guard names != previous.names || buildID != previous.storeBuildID else { return 0 }
        // The same row, changed in place: trips' sets are merged in row order (a later trip winning a shared
        // spot), and that order must not move.
        let set = OfflinePlaceNameSet(id: previous.id, tripID: tripID, storeBuildID: buildID, names: names)
        try database.execute("UPDATE entities SET payload=? WHERE id=? AND kind='offlinePlaceNames'",
                             [.data(try JSONEncoder().encode(set)), .text(set.id.uuidString)])
        return added
    }

    static func names(_ names: OfflineNames, include name: String) -> Bool { names.all.contains(name) }

    /// The trips whose kept place names include some saved with one name only, or (given `buildID`) from
    /// another build of the store, and the trips whose landmarks were found in another build.
    public func tripsWithUnlocalizedPlaceNames(buildID: String? = nil) throws -> [UUID] {
        var trips = try database.entities("offlinePlaceNames", as: OfflinePlaceNameSet.self)
            .filter { set in (buildID != nil && set.storeBuildID != buildID)
                || set.names.values.contains { entry in entry.names == nil || (buildID != nil && entry.storeBuildID != buildID) } }.map(\.tripID)
        if let buildID {
            trips += try database.entities("recallLandmarkCandidates", as: RecallLandmarkCandidateSet.self)
                .filter { $0.storeBuildID != buildID && !$0.storeBuildID.isEmpty }.map(\.tripID)
        }
        var seen = Set<UUID>()
        return trips.filter { seen.insert($0).inserted }
    }

    /// The trip's landmark candidates and visits take the names of `places` when they were found in another
    /// build of it, matched by landmark key; nothing else changes (an owner's answer is matched by key and
    /// keeps its own names). Returns how many landmark names changed.
    @discardableResult public func renameLandmarks(tripID: UUID, places: OfflinePlaceStore) throws -> Int {
        guard let kept = try landmarkCandidates(tripID: tripID), !kept.storeBuildID.isEmpty, kept.storeBuildID != places.namesID else { return 0 }
        let keys = kept.candidates.map(\.key)
        // Each landmark's kept point lies inside its footprint: a store with no list of keys finds it there.
        let points = Dictionary(kept.candidates.map { ($0.key, E7Point(latitude: $0.latitude, longitude: $0.longitude)) }, uniquingKeysWith: { first, _ in first })
        let asked = try OfflinePlaceStoreInUse.askInOrder([keys], of: places) { reader, chunk in try reader.names(of: chunk, at: points) }
        guard asked.complete, let found = asked.answers.first else { return 0 }
        var changed = 0
        let candidates = kept.candidates.map { candidate -> RecallLandmarkCandidate in
            guard let names = found[candidate.key], names != candidate.names else { return candidate }
            var renamed = candidate
            renamed.names = names
            changed += 1
            return renamed
        }
        let byKey = Dictionary(candidates.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let candidateSet = RecallLandmarkCandidateSet(id: UUID(), tripID: tripID, storeBuildID: places.namesID, candidates: candidates)
        var visitSet: RecallLandmarkVisitSet?
        if let set = try recallLandmarkVisits(tripID: tripID) {
            let visits = set.visits.map { visit -> RecallLandmarkVisit in
                let names = byKey[visit.landmarkKey]?.names ?? visit.names
                let alternatives = visit.alternatives.map { alternative in
                    var renamed = alternative
                    if let candidate = byKey[alternative.key] {
                        renamed.name = candidate.title
                        renamed.names = candidate.names.isEmpty ? nil : candidate.names
                    }
                    return renamed
                }
                guard names != visit.names || alternatives != visit.alternatives else { return visit }
                return visit.renamed(names, alternatives: alternatives)
            }
            visitSet = RecallLandmarkVisitSet(id: set.id, tripID: tripID, analysisID: set.analysisID, storeBuildID: places.namesID,
                                              recognizerVersion: set.recognizerVersion, visits: visits)
        }
        try Task.checkCancellation()
        try database.execute("BEGIN IMMEDIATE")
        do {
            try replace(kind: "recallLandmarkCandidates", tripID: tripID, with: candidateSet, id: candidateSet.id)
            if let visitSet { try replace(kind: "recallLandmarkVisits", tripID: tripID, with: visitSet, id: visitSet.id) }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return changed
    }

    /// What the store says about a spot, in full; nil `found` when it names nothing there.
    struct SpotAnswer: Equatable { var key: String; var found: OfflinePlaceName? }
    /// A spot's answer from the store; nil `entry` when the store names nothing there.
    struct SpotName: Equatable { var key: String; var entry: OfflinePlaceNameSet.Entry? }

    /// One position for each spot, the first in time: photos with a position, then stays, then `extra`.
    static func placeNameSpots(_ workspace: TripWorkspace, extra: [GeoCoordinate]) -> [(key: String, coordinate: GeoCoordinate)] {
        let trip = workspace.revision.trip
        let photos = workspace.photos.compactMap { moment -> (Date, GeoCoordinate)? in
            guard moment.locationBasis != .unknown, let coordinate = moment.coordinate, !coordinate.isNullIsland else { return nil }
            return (moment.time ?? trip.start, coordinate)
        }
        let stays = (workspace.analysis?.visits ?? []).map { ($0.start, $0.coordinate) }
        let timed = (photos + stays).sorted { $0.0 < $1.0 }.map(\.1)
        var seen = Set<String>(), spots: [(key: String, coordinate: GeoCoordinate)] = []
        for coordinate in timed + extra.filter({ !$0.isNullIsland }) {
            let key = OfflinePlaceNameSet.key(coordinate)
            if seen.insert(key).inserted { spots.append((key, coordinate)) }
        }
        return spots
    }
}
