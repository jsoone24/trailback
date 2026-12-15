import Foundation
import JourneyCore

/// The open trip's airport catalog: the bundled one with the aerodromes the last 다시 계산 kept from the
/// place store (`collectOfflineAirports`). Read from the library only, so viewing never needs the store.
extension ArchiveStore {
    func tripAirportCatalog(_ workspace: TripWorkspace) async -> Result<AirportCatalog, Error> {
        let bundled = AirportResource.catalog
        guard case .success(let catalog) = bundled else { return bundled }
        let set = try? await session?.offlineAirportSet(tripID: workspace.revision.trip.id)
        let merged = catalog.merging(set ?? nil)
        if tripWorkspace?.revision.trip.id == workspace.revision.trip.id, recallAirportCatalog?.sourceDigest != merged.sourceDigest {
            recallAirportCatalog = merged
        }
        return .success(merged)
    }

    /// The airports a flight drawn from `from` to `to` left and reached, when both are clear.
    func flightAirports(from: GeoCoordinate, to: GeoCoordinate) -> (from: AirportPlace, to: AirportPlace)? {
        guard let catalog = recallAirportCatalog, let a = catalog.airport(at: from), let b = catalog.airport(at: to), a.id != b.id else { return nil }
        return (a, b)
    }

    /// "동문공항 → 서문공항" for a hop the map draws as a flight.
    /// The ends are those of the line the map draws for it, else the move's first and last positions.
    /// Worked out once per hop for the map and catalog shown, not on every redraw of its row.
    func flightHopText(movementID: UUID, start: Date, end: Date) -> String? {
        let key = "\(recallMapGeneration)|\(tripWorkspaceGeneration)|\(tripWorkspace?.analysis?.id.uuidString ?? "")|\(recallAirportCatalog?.sourceDigest ?? "")|\(appleRecallDirections.joinedFlights.map { "\($0.start.timeIntervalSince1970)-\($0.end.timeIntervalSince1970)" }.joined(separator: ","))"
        if flightHopTexts.key != key { flightHopTexts = (key, [:]) }
        if let known = flightHopTexts.texts[movementID] { return known }
        let text = computeFlightHopText(movementID: movementID, start: start, end: end)
        flightHopTexts.texts[movementID] = .some(text)
        return text
    }

    private func computeFlightHopText(movementID: UUID, start: Date, end: Date) -> String? {
        var ends: (GeoCoordinate, GeoCoordinate)?
        // A move inside flights the owner chose that meet names the airports of that one flight.
        if let joined = appleRecallDirections.joinedFlight(over: start, end) {
            ends = (joined.from, joined.to)
        } else if let layer = recallMapState?.map.layers.first(where: { $0.movementID == movementID && $0.geometry.count >= 2
               && $0.start < end && $0.end > start && ($0.travelMode == .flight || $0.isUnreviewedFlightHop) }),
           let first = layer.geometry.first, let last = layer.geometry.last {
            ends = (first, last)
        } else if let workspace = tripWorkspace, let movement = workspace.analysis?.movements.first(where: { $0.id == movementID }) {
            let ids = Set(movement.pointIDs)
            let points = workspace.observations.filter { ids.contains($0.id) }.sorted { $0.timestamp < $1.timestamp }
            if let first = points.first, let last = points.last { ends = (first.coordinate, last.coordinate) }
        }
        guard let ends, let airports = flightAirports(from: ends.0, to: ends.1) else { return nil }
        return airports.from.displayName + " → " + airports.to.displayName
    }
}
