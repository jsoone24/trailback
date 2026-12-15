import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// While the same trip's next revision or analysis is worked out, its days are read from the previous
/// chronology instead of the trip opening again; never for another trip, a past analysis or a new period.
struct RecallChronologyFallbackTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private func trip(_ id: UUID, days: Double = 3, zone: String = "UTC") -> TravelTrip {
        TravelTrip(id: id, title: "여행", start: Self.start, end: Self.start.addingTimeInterval(days * 86_400 - 1), timeZoneID: zone,
                   photoIDs: [], evidenceSourceIDs: [])
    }
    private func workspace(_ trip: TravelTrip, revision: UUID = UUID(), analysis: UUID? = UUID(), historical: Bool = false) -> TripWorkspace {
        let revision = TripRevision(id: revision, trip: trip, createdAt: Self.start, supersedesID: nil)
        let analysis = analysis.map { TripAnalysis(id: $0, tripRevisionID: revision.id, inputSignature: "fixture", generatedAt: Self.start,
            algorithm: "fixture", visits: [], movements: [], photos: [], warnings: [], observationIDs: nil, providerIntervals: nil) }
        return TripWorkspace(revision: revision, analysis: analysis, isAnalysisStale: false, observations: [], photos: [],
                             photoNeighborIDs: [:], intervals: [], isHistorical: historical)
    }

    @Test func theSameTripKeepsItsPreviousDaysAndAnotherTripDoesNot() {
        let tripID = UUID(), kept = trip(tripID), revision = UUID(), analysis = UUID()
        func match(_ workspace: TripWorkspace, keptTrip: TravelTrip? = nil) -> ArchiveStore.RecallChronologyMatch {
            ArchiveStore.recallChronologyMatch(keptRevision: revision, keptAnalysis: analysis, keptTrip: keptTrip ?? kept, for: workspace)
        }
        #expect(match(workspace(kept, revision: revision, analysis: analysis)) == .current)
        // A photo taken out: a new revision, then its new analysis.
        #expect(match(workspace(kept, analysis: nil)) == .previous)
        #expect(match(workspace(kept)) == .previous)
        #expect(match(workspace(kept, revision: revision)) == .previous)
        // Another trip, a past analysis looked back at, or a changed period or zone opens the trip again.
        #expect(match(workspace(trip(UUID()))) == .none)
        #expect(match(workspace(kept, historical: true)) == .none)
        #expect(match(workspace(trip(tripID, days: 4))) == .none)
        #expect(match(workspace(trip(tripID, zone: "Asia/Seoul"))) == .none)
        #expect(ArchiveStore.recallChronologyMatch(keptRevision: nil, keptAnalysis: nil, keptTrip: nil, for: workspace(kept)) == .none)
        // Days worked out for a past analysis looked back at are never read for the trip's current one.
        #expect(ArchiveStore.recallChronologyMatch(keptRevision: revision, keptAnalysis: analysis, keptTrip: kept, keptHistorical: true,
                                                   for: workspace(kept)) == .none)
        #expect(ArchiveStore.recallChronologyMatch(keptRevision: revision, keptAnalysis: analysis, keptTrip: kept, keptHistorical: true,
                                                   for: workspace(kept, revision: revision, analysis: analysis, historical: true)) == .current)
    }

    /// The map's airport stops and the kept chronology read one key, so the stops show for the workspace they were made for.
    @MainActor @Test func theMapsAirportStopsReadTheChronologysOwnKey() {
        let store = ArchiveStore(), shown = workspace(trip(UUID()))
        let key = store.recallChronologyKey(for: shown)
        #expect(key == store.recallChronologyKey(for: shown))
        #expect(key.hasPrefix("\(shown.revision.id):\(shown.analysis!.id.uuidString):"))
        #expect(key != store.recallChronologyKey(for: workspace(shown.revision.trip)))
    }

    @MainActor @Test func whatSavesFromTheDaysWaitsForTheCurrentOnes() {
        let store = ArchiveStore(), kept = trip(UUID())
        let previous = workspace(kept), next = workspace(kept)
        store.recallChronologyTripRevisionID = previous.revision.id
        store.recallChronologyAnalysisID = previous.analysis?.id
        store.recallChronologyTrip = kept
        store.recallChronologyError = "fixture"
        // A chronology that failed is current only for its own revision; it is never shown for the next.
        #expect(store.recallChronologyIsCurrent(for: previous))
        #expect(!store.recallChronologyIsCurrent(for: next))
        #expect(!store.hasResolvedRecallDates(for: next))
        #expect(store.shownRecallChronology(for: next) == nil)
    }
}

/// A calculation of some days or photos looks at those days' train rides and skips the airports only while the
/// trip's last whole pass covers the analysis it started on; otherwise every ride and airport is looked for.
struct TripWidePassTests {
    private static let midnight = Date(timeIntervalSince1970: 1_781_395_200)
    private let days = (0..<3).map { TripRecallDay(id: "day\($0 + 1)", number: $0 + 1,
        interval: .init(start: TripWidePassTests.midnight.addingTimeInterval(Double($0) * 86_400), duration: 86_400)) }

    @Test func aStoppedWholeTripRunLeavesTheNextPartRunToLookAtTheWholeTrip() {
        let a = UUID(), b = UUID()
        // No pass at all, or one for another analysis (a whole-trip run stopped before its train step).
        #expect(TripWidePass.scope(nil, wholeTrip: false, startedOn: a, analyzed: nil, ridesOn: a, days: [days[0]], keepsAirports: true) == (nil, true))
        let other = TripWidePass(analysisID: UUID())
        #expect(TripWidePass.scope(other, wholeTrip: false, startedOn: a, analyzed: b, ridesOn: b, days: [days[0]], keepsAirports: true) == (nil, true))
        // The whole trip always.
        #expect(TripWidePass.scope(TripWidePass(analysisID: a), wholeTrip: true, startedOn: a, analyzed: b, ridesOn: b, days: nil, keepsAirports: false) == (nil, true))
        // A covered analysis: that day only; airports skipped only for photos taken out.
        let covered = TripWidePass(analysisID: a)
        #expect(TripWidePass.scope(covered, wholeTrip: false, startedOn: a, analyzed: nil, ridesOn: a, days: [days[1]], keepsAirports: true) == ([days[1]], false))
        #expect(TripWidePass.scope(covered, wholeTrip: false, startedOn: a, analyzed: b, ridesOn: b, days: [days[1]], keepsAirports: false) == ([days[1]], true))
        // The analysis changed under the run by something else, or the days are not known.
        #expect(TripWidePass.scope(covered, wholeTrip: false, startedOn: a, analyzed: nil, ridesOn: b, days: [days[1]], keepsAirports: true) == (nil, true))
        #expect(TripWidePass.scope(covered, wholeTrip: false, startedOn: a, analyzed: nil, ridesOn: a, days: nil, keepsAirports: true) == (nil, true))
    }

    @Test func anAnalysisWorkedOutForAChangeKeepsItsDaysUntilTheyAreLookedAt() throws {
        let a = UUID(), b = UUID(), c = UUID()
        let covered = TripWidePass(analysisID: a)
        #expect(covered.following(from: UUID(), to: b, days: [days[0]], addsPositions: false) == nil)
        // A photo taken out of day 3, then (that run stopped) one put back on day 1: both days, and the airports again.
        let first = try #require(covered.following(from: a, to: b, days: [days[2]], addsPositions: false))
        #expect(first == TripWidePass(analysisID: b, days: [days[2]], airportsHold: true))
        let second = try #require(first.following(from: b, to: c, days: [days[0]], addsPositions: true))
        #expect(second == TripWidePass(analysisID: c, days: [days[0], days[2]], airportsHold: false))
        #expect(TripWidePass.scope(second, wholeTrip: false, startedOn: c, analyzed: nil, ridesOn: c, days: [days[0]], keepsAirports: true)
                == ([days[0], days[2]], true))
    }
}
