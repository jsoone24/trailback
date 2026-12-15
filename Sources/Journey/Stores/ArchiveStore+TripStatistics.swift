import Foundation
import JourneyCore

/// The open trip's counts for its title line, day headers and day strip: worked out off the main thread
/// once per change of what they read, never while a view draws.
extension ArchiveStore {
    /// Counts for the open trip, or nil until they are ready for what it shows now. After a change to the
    /// same trip the last counts stand until the new ones arrive; another trip's counts never do.
    func tripStatistics(for workspace: TripWorkspace) -> TripStatistics? {
        // Read first, so a view asking before the counts are ready draws again once they are.
        let statistics = itinerary.statistics
        guard itinerary.statisticsTripID == workspace.revision.trip.id,
              itinerary.statisticsKey == tripStatisticsKey(workspace) else { return nil }
        return statistics
    }

    /// The trip's last counts while new ones are worked out, so the title line keeps its figures instead
    /// of dropping them for a moment after each change. Nil until the trip has had counts.
    func latestTripStatistics(for workspace: TripWorkspace) -> TripStatistics? {
        itinerary.statisticsTripID == workspace.revision.trip.id ? itinerary.statistics : nil
    }

    /// Works the counts out again when the trip, its analysis, the owner's saved modes, the photos set
    /// aside, the days photos were put in or the days have changed since they were made.
    func prepareTripStatistics(_ workspace: TripWorkspace) {
        let key = tripStatisticsKey(workspace)
        guard itinerary.statisticsKey != key, let days = try? recallDays(for: workspace) else { return }
        itinerary.statisticsKey = key
        itinerary.statisticsTask?.cancel()
        let hidden = hiddenOffRoutePhotoIDs
        let photos = workspace.photos.filter { !hidden.contains($0.id) }
        let saved = savedHopModes(workspace)
        let infersFlights = !workspace.unusedModes.contains(.flight), grounded = workspace.flightlessDays
        let placements = itineraryDayPlacements
        // The airports the trip map draws its flights with, so the distances count the same lines.
        let airports = recallAirportCatalog?.flightAirports
        let tripID = workspace.revision.trip.id
        itinerary.statisticsTask = Task { [weak self] in
            let statistics = await Task.detached(priority: .utility) {
                TripStatistics(photos: photos, days: days, savedModes: saved, infersFlights: infersFlights, grounded: grounded, placements: placements,
                               airports: airports)
            }.value
            guard let self, !Task.isCancelled, self.itinerary.statisticsKey == key else { return }
            self.itinerary.statistics = statistics
            self.itinerary.statisticsTripID = tripID
        }
    }

    /// The analysis's hops with the mode the owner saved for them, in force now.
    private func savedHopModes(_ workspace: TripWorkspace) -> [TripStatistics.SavedMode] {
        guard let analysis = workspace.analysis else { return [] }
        let reviews = itineraryReviews(analysisID: analysis.id)
        return analysis.movements.compactMap { movement in
            guard movement.end >= movement.start, let own = reviews[movement.id],
                  let mode = HopModeHistory(reviews: own, candidateID: movement.id, analysisID: analysis.id).current else { return nil }
            return .init(interval: DateInterval(start: movement.start, end: movement.end), mode: mode)
        }
    }

    func tripStatisticsKey(_ workspace: TripWorkspace) -> String {
        let reviews = snapshot?.trips.reviews ?? []
        let hidden = hiddenOffRoutePhotoIDs.map(\.uuidString).sorted().joined(separator: ",")
        let placed = itineraryDayPlacements.map { $0.key.uuidString + "=" + $0.value }.sorted().joined(separator: ",")
        let days = (try? recallDays(for: workspace)) ?? []
        return [workspace.revision.id.uuidString, workspace.analysis?.id.uuidString ?? "-", "\(reviews.count)",
                reviews.last?.id.uuidString ?? "-", hidden, placed, "\(days.count)", days.first?.id ?? "-",
                "\(days.first?.interval.start.timeIntervalSince1970 ?? 0)", "\(days.last?.interval.end.timeIntervalSince1970 ?? 0)",
                "\(workspace.unusedModes.contains(.flight))", recallAirportCatalog?.sourceDigest ?? "-",
                workspace.flightlessDays.map { "\($0.start.timeIntervalSince1970)-\($0.end.timeIntervalSince1970)" }.joined(separator: ",")].joined(separator: "|")
    }
}
