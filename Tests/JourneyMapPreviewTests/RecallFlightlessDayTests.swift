import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// The trip's statistics follow a no-flight day's whole span, as the map does, and the days' saved
/// modes are not realigned while the trip is still opening. Synthetic dates only.
@Suite(.serialized) @MainActor struct RecallFlightlessDayTests {
    private func workspace(dayEnd: TimeInterval) -> TripWorkspace {
        let start = Date(timeIntervalSince1970: 1_668_550_400)
        let trip = TravelTrip(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, title: "Synthetic", start: start,
            end: start.addingTimeInterval(2 * 86_400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let revision = TripRevision(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, trip: trip, createdAt: start, supersedesID: nil)
        var workspace = TripWorkspace(revision: revision, analysis: nil, isAnalysisStale: false, observations: [], photos: [],
            photoNeighborIDs: [:], intervals: [], isHistorical: false)
        workspace.dayUnusedModes = [.init(dayID: "day-1", start: start, end: start.addingTimeInterval(dayEnd), unusedModes: [.flight])]
        return workspace
    }

    @Test func movingOnlyTheEndOfANoFlightDayWorksTheStatisticsOutAgain() {
        let store = ArchiveStore()
        let day = workspace(dayEnd: 86_400), later = workspace(dayEnd: 86_400 + 2 * 3600)
        #expect(day.flightlessDays.first?.start == later.flightlessDays.first?.start)
        #expect(store.tripStatisticsKey(day) != store.tripStatisticsKey(later))
        #expect(store.tripStatisticsKey(day) == store.tripStatisticsKey(workspace(dayEnd: 86_400)))
    }

    @Test func aTripStillOpeningIsNotRealignedButAFailedOpeningIsNotWaitedOn() {
        let store = ArchiveStore()
        #expect(!store.isOpeningTrip)
        store.recallOpening = .opening
        #expect(store.isOpeningTrip)
        store.recallOpening = .checkingRoutes
        #expect(store.isOpeningTrip)
        store.recallOpening = .failed("synthetic")
        #expect(!store.isOpeningTrip)
    }
}
