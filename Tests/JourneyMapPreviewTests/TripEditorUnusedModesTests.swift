import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// Editing a trip that is not the open one never shows, and so never clears, its saved unused modes.
struct TripEditorUnusedModesTests {
    private func revision(_ title: String, zone: String = "UTC") -> TripRevision {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let trip = TravelTrip(id: UUID(), title: title, start: start, end: start.addingTimeInterval(86_400), timeZoneID: zone,
            photoIDs: [], evidenceSourceIDs: [])
        return TripRevision(id: UUID(), trip: trip, createdAt: start, supersedesID: nil)
    }

    @Test func theModesOfATripThatIsNotOpenAreNotLoadedSoTheEditorWritesNone() {
        let open = revision("Open"), other = revision("Other")
        var workspace = TripWorkspace(revision: open, analysis: nil, isAnalysisStale: false, observations: [], photos: [],
            photoNeighborIDs: [:], intervals: [], isHistorical: false)
        workspace.unusedModes = [.rail, .flight]
        // The open trip starts from what is saved for it.
        #expect(TripDraft.loadedUnusedModes(editing: open.trip.id, workspace: workspace) == [.rail, .flight])
        // Another trip's modes are unknown here, not empty: nil hides the row and saves nothing.
        #expect(TripDraft.loadedUnusedModes(editing: other.trip.id, workspace: workspace) == nil)
        #expect(TripDraft.loadedUnusedModes(editing: other.trip.id, workspace: nil) == nil)
        let draft = TripDraft(existing: other, start: other.trip.start, end: other.trip.end, photos: [], sources: [],
            unusedModes: TripDraft.loadedUnusedModes(editing: other.trip.id, workspace: workspace))
        #expect(draft.unusedModes == nil)
        // A new trip has nothing saved yet and starts with every mode in use.
        #expect(TripDraft(existing: nil, start: open.trip.start, end: open.trip.end, photos: [], sources: [],
            unusedModes: TripDraft.loadedUnusedModes(editing: nil, workspace: workspace)).unusedModes == [])
    }

    /// The editor has no zone to pick, so a saved zone this system does not know cannot block saving.
    @Test func aSavedZoneTheSystemDoesNotKnowIsReplacedSoTheTripCanBeSaved() {
        let unknown = revision("Unknown zone", zone: "Nowhere/Invented")
        let draft = TripDraft(existing: unknown, start: unknown.trip.start, end: unknown.trip.end, zone: "Asia/Seoul", photos: [], sources: [])
        #expect(draft.zone == "Asia/Seoul" && draft.startZone == "Asia/Seoul" && draft.endZone == "Asia/Seoul" && !draft.localDays)
        let known = revision("Known zone", zone: "Europe/Paris")
        #expect(TripDraft(existing: known, start: known.trip.start, end: known.trip.end, zone: "Asia/Seoul", photos: [], sources: []).zone == "Europe/Paris")
        // Once the open trip's days are worked out, its dates are read where its first and last days were.
        let local = TripDraft(existing: known, start: known.trip.start, end: known.trip.end,
            periodZones: ("Europe/Paris", "America/Los_Angeles"), photos: [], sources: [])
        #expect(local.zone == "Europe/Paris" && local.endZone == "America/Los_Angeles" && local.localDays)
    }
}
