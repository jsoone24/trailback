import Foundation

extension LibrarySession {
    /// The aerodromes the last calculation kept for a trip; nil before one ran with the place store.
    public func offlineAirportSet(tripID: UUID) throws -> OfflineAirportSet? {
        try database.entities("offlineAirportSet", as: OfflineAirportSet.self).last { $0.tripID == tripID }
    }

    /// The airports of a trip's flights: the app's bundled catalog (`useAirports`) with the aerodromes the
    /// last calculation kept for the trip. Nil when the app gave no catalog: then only a hop's length and
    /// speed make it a flight.
    func flightAirports(tripID: UUID) throws -> FlightAirports? {
        guard let bundled = bundledAirports?() else { return nil }
        let set = try offlineAirportSet(tripID: tripID)
        // The set's id too: a set kept again for its names alone has the same digest.
        let key = bundled.sourceDigest + ":" + (set?.digest ?? "") + ":" + (set?.id.uuidString ?? "")
        if let cached = flightAirportsCache, cached.tripID == tripID, cached.key == key { return cached.airports }
        let airports = bundled.merging(set).flightAirports
        flightAirportsCache = (tripID, key, airports)
        return airports
    }

    /// Keeps the coded aerodromes the place store has around the trip's positions (photos and location
    /// records, each 0.5° cell they touch and 50 km around it), so the trip's airports and flights are
    /// known without the store. Without the store, when it stops answering or when it was built for an
    /// area none of the trip is in, the set from an earlier calculation stays as it is and nothing throws.
    @discardableResult public func collectOfflineAirports(tripID: UUID, places: OfflinePlaceStore?) throws -> OfflineAirportSet? {
        let previous = try offlineAirportSet(tripID: tripID)
        guard let places else { return previous }
        let workspace = try tripWorkspace(tripID: tripID)
        let positions = Self.airportPositions(workspace)
        // A store built for another area knows nothing of this trip: what was kept stays.
        guard positions.contains(where: places.covers) else { return previous }
        let boxes = OfflineAirportSet.boxes(around: positions)
        // The boxes in a few runs per worker, each run on a connection of its own; a box the store does
        // not answer leaves the earlier set as it is, as when they were asked in turn.
        let runLength = max(1, boxes.count / (RoutingTuning.workers * 2))
        let runs = stride(from: 0, to: boxes.count, by: runLength).map { Array(boxes[$0..<min($0 + runLength, boxes.count)]) }
        let asked = try OfflinePlaceStoreInUse.askInOrder(runs, of: places) { reader, run -> [OfflineAirport] in
            try run.flatMap { box in try Task.checkCancellation(); return try reader.airports(in: box) }
        }
        try Task.checkCancellation()
        guard asked.complete else { return previous }
        var all: [Int64: OfflineAirport] = [:]
        for airport in asked.answers.joined() { all[airport.id] = airport }
        let found = Array(all.values)
        let set = OfflineAirportSet(tripID: tripID, storeBuildID: places.buildID, airports: OfflineAirportSet.airports(found))
        // The same airports: kept, unless their names changed (read now in another language, say).
        if let previous, previous.digest == set.digest, previous.airports.map(\.names) == set.airports.map(\.names) { return previous }
        try database.execute("BEGIN IMMEDIATE")
        do {
            for old in try database.entities("offlineAirportSet", as: OfflineAirportSet.self) where old.tripID == tripID {
                try database.execute("DELETE FROM entities WHERE id=? AND kind='offlineAirportSet'", [.text(old.id.uuidString)])
            }
            try database.insert(set, id: set.id, kind: "offlineAirportSet")
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return set
    }

    /// The positions a trip's airports are looked for around: its location records and its photos.
    static func airportPositions(_ workspace: TripWorkspace) -> [GeoCoordinate] {
        let trip = workspace.revision.trip
        return workspace.observations.filter { $0.timestamp >= trip.start && $0.timestamp <= trip.end }.map(\.coordinate)
            + workspace.photos.compactMap(\.coordinate)
    }
}
