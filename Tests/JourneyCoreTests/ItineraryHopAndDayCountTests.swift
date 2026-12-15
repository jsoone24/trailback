import Foundation
import Testing
@testable import JourneyCore

struct ItineraryHopAndDayCountTests {
    @Test func dayStripCountsEveryPhotoOnItsOwnDayAndLeavesEmptyDaysAtZero() throws {
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        let trip = TravelTrip(id: UUID(), title: "Synthetic", start: start, end: start.addingTimeInterval(4 * 86400 - 1),
            timeZoneID: "Etc/GMT-9", photoIDs: [], evidenceSourceIDs: [])
        let days = try TripRecallDay.days(for: trip)
        let first = days[0].interval.start
        let times = [first, first.addingTimeInterval(3600), days[2].interval.start.addingTimeInterval(10),
                     days[days.count - 1].interval.end.addingTimeInterval(-1), first.addingTimeInterval(-1), days[days.count - 1].interval.end]
        let counts = TripRecallDay.photoCounts(times: times, days: days)
        #expect(counts.count == days.count)
        #expect(counts[days[0].id] == 2 && counts[days[1].id] == 0 && counts[days[2].id] == 1)
        #expect(counts[days[days.count - 1].id] == 1)
        #expect(counts.values.reduce(0, +) == 4)   // the two times outside the trip are not counted
        #expect(TripRecallDay.photoCounts(times: times, days: []).isEmpty)
        // The same search finds the day a photo of the map belongs to, so the itinerary can scroll there.
        #expect(TripRecallDay.index(containing: days[2].interval.start.addingTimeInterval(10), in: days) == 2)
        #expect(TripRecallDay.index(containing: days[days.count - 1].interval.end.addingTimeInterval(-1), in: days) == days.count - 1)
        #expect(TripRecallDay.index(containing: first.addingTimeInterval(-1), in: days) == nil)
        #expect(TripRecallDay.index(containing: days[days.count - 1].interval.end, in: days) == nil)
        #expect(TripRecallDay.index(containing: first, in: []) == nil)
    }

    @Test func hopRowSaysWhichPlacesItJoins() {
        #expect(RecallHopPlaces.text(from: "강변", to: "중앙역") == "강변 → 중앙역")
        #expect(RecallHopPlaces.text(from: " 강변 ", to: "강변") == "강변 안에서")
        #expect(RecallHopPlaces.text(from: nil, to: "중앙역") == "장소 미확인 → 중앙역")
        #expect(RecallHopPlaces.text(from: "강변", to: "  ") == "강변 → 장소 미확인")
        #expect(RecallHopPlaces.text(from: nil, to: nil) == "장소 미확인 → 장소 미확인")
    }

    @Test func hopHistoryKeepsEachChangeAndTakesTheNewestBackToTheOneBefore() {
        let movement = UUID(), analysis = UUID(), other = UUID()
        func review(_ minutes: Double, _ decision: TripReviewRevision.Decision, _ mode: TravelMode, candidate: UUID? = nil) -> TripReviewRevision {
            TripReviewRevision(id: UUID(), analysisID: analysis, candidateID: candidate ?? movement, decision: decision, title: "", mode: mode,
                reason: "synthetic", createdAt: Date(timeIntervalSince1970: minutes * 60), supersedesID: nil)
        }
        #expect(HopModeHistory(reviews: [], candidateID: movement, analysisID: analysis).canRevert == false)
        let reviews = [review(3, .accepted, .rail), review(1, .accepted, .walking), review(2, .accepted, .walking),
                       review(4, .accepted, .flight, candidate: other), review(5, .unreviewed, .unknown), review(6, .accepted, .road)]
        let history = HopModeHistory(reviews: reviews, candidateID: movement, analysisID: analysis)
        // Saving walking twice is one change; another hop's reviews are not this hop's history.
        #expect(history.entries.map(\.mode) == [.walking, .rail, nil, .road])
        #expect(history.current == .road && history.revertTarget == nil && history.canRevert)
        #expect(history.earlier.map(\.mode) == [nil, .rail, .walking])
        let once = HopModeHistory(reviews: [review(1, .accepted, .cycling)], candidateID: movement, analysisID: analysis)
        #expect(once.current == .cycling && once.revertTarget == nil && once.earlier.isEmpty)
        let reverted = HopModeHistory(reviews: [review(1, .accepted, .cycling), review(2, .unreviewed, .unknown)], candidateID: movement, analysisID: analysis)
        #expect(reverted.current == nil && reverted.revertTarget == .cycling)
    }

    @Test func aModeTheOwnerChoseRoutesALongGapTheAutomaticPlanLeavesOut() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg")
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 23:00:00", coordinate: (0, 0.002))
        let (library, trip) = try await helper.trip(fixture)
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let automatic = try RecallRoadRoutingPlan(workspace: workspace)
        let gap = try #require(automatic.skipped.first { $0.reason == .longGap })
        #expect(automatic.tasks.isEmpty)
        let chosen = try RecallRoadRoutingPlan(workspace: workspace, acceptedModes: [gap.movementID: .walking])
        #expect(chosen.tasks.map(\.movementID) == [gap.movementID] && chosen.tasks.map(\.mode) == [.walking])
        #expect(!chosen.skipped.contains { $0.movementID == gap.movementID })
    }

    /// The owner's saved mode wins over the plan's own rules: on a long gap and on a jump too fast for
    /// any road every mode draws the hop (a route that does not fit the time is still drawn, inferred).
    @Test func savedChoicesDrawOnlyWhereTheDirectionsListTakesThem() async throws {
        func drawn(_ second: (time: String, coordinate: (Double, Double))) async throws -> Set<TravelMode> {
            let fixture = try ArchiveFixture(); defer { fixture.clean() }
            let helper = PhotoGPSEvidenceTests()
            _ = try helper.photo(fixture, "A.jpg")
            _ = try helper.photo(fixture, "B.jpg", time: second.time, coordinate: second.coordinate)
            let (library, trip) = try await helper.trip(fixture)
            _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
            let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
            let movement = try #require(workspace.analysis?.movements.first)
            let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
            return RecallRoadRoutingPlan.drawnChoices(for: movement, points: movement.pointIDs.compactMap { byID[$0] },
                choices: [.walking, .road, .cycling, .rail, .flight])
        }
        #expect(try await drawn(("2026:06:14 23:00:00", (0, 0.002))) == [.walking, .road, .cycling, .rail, .flight])
        #expect(try await drawn(("2026:06:14 00:10:00", (0, 3))) == [.walking, .road, .cycling, .rail, .flight])
    }
}

