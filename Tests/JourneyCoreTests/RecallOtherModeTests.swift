import Foundation
import Testing
@testable import JourneyCore

/// 기타: a move travelled by something the app has no mode for, kept as the move's review with the
/// owner's name. Synthetic reviews and photos only.
struct RecallOtherModeTests {
    private let analysis = UUID(), movement = UUID()
    private func review(_ minutes: Double, _ decision: TripReviewRevision.Decision, _ mode: TravelMode, title: String = "",
                        reason: String = "synthetic", candidate: UUID? = nil) -> TripReviewRevision {
        TripReviewRevision(id: UUID(), analysisID: analysis, candidateID: candidate ?? movement, decision: decision, title: title, mode: mode,
            reason: reason, createdAt: Date(timeIntervalSince1970: minutes * 60), supersedesID: nil)
    }
    private func other(_ minutes: Double, _ name: String, candidate: UUID? = nil) -> TripReviewRevision {
        review(minutes, .accepted, .unknown, title: name, reason: RecallOtherMode.reason, candidate: candidate)
    }

    @Test func theMarkerRoundTripsAndNothingElseReadsAsANamedMode() {
        #expect(RecallOtherMode.normalized("  케이블카 ") == "케이블카")
        #expect(RecallOtherMode.normalized("말  \n 수레") == "말 수레")
        #expect(RecallOtherMode.normalized("   ") == nil && RecallOtherMode.normalized("") == nil)
        #expect(RecallOtherMode.normalized(String(repeating: "가", count: 40))?.count == RecallOtherMode.maximumNameLength)
        let saved = other(1, " 곤돌라 ")
        #expect(RecallOtherMode.name(of: saved) == "곤돌라" && RecallOtherMode.isOther(saved))
        #expect(RecallOtherMode.acceptedMode(saved) == .unknown)
        // An accepted review without a mode and without the marker (an older one, or a visit's) is no name.
        #expect(RecallOtherMode.name(of: review(1, .accepted, .unknown, title: "검토한 머문 곳")) == nil)
        #expect(RecallOtherMode.acceptedMode(review(1, .accepted, .unknown, title: "x")) == nil)
        // The marker on anything but an accepted mode-less review is no name either.
        #expect(RecallOtherMode.name(of: review(1, .unreviewed, .unknown, title: "곤돌라", reason: RecallOtherMode.reason)) == nil)
        #expect(RecallOtherMode.name(of: review(1, .accepted, .rail, title: "곤돌라", reason: RecallOtherMode.reason)) == nil)
        #expect(RecallOtherMode.acceptedMode(review(1, .accepted, .rail)) == .rail)
        #expect(RecallOtherMode.acceptedMode(review(1, .dismissed, .rail)) == nil)
        #expect(RecallOtherMode.name(of: other(1, "  ")) == nil)
        #expect(RecallOtherMode.spoken("케이블카") == "기타 · 케이블카" && RecallOtherMode.text(nil) == "기타")
    }

    @Test func theHopsHistoryKeepsTheNameAndARenameIsAChange() {
        let reviews = [review(1, .accepted, .walking), other(2, "케이블카"), other(3, "케이블카"), other(4, "곤돌라"),
                       review(5, .unreviewed, .unknown)]
        let history = HopModeHistory(reviews: reviews, candidateID: movement, analysisID: analysis)
        #expect(history.entries.map(\.mode) == [.walking, .unknown, .unknown, nil])
        #expect(history.entries.map(\.name) == [nil, "케이블카", "곤돌라", nil])
        #expect(history.current == nil && history.currentName == nil)
        let named = HopModeHistory(reviews: Array(reviews.prefix(4)), candidateID: movement, analysisID: analysis)
        #expect(named.current == .unknown && named.currentName == "곤돌라")
        #expect(named.revertTarget == .unknown && named.revertTargetName == "케이블카")
        // An older accepted review without the marker stays the automatic choice, as before.
        let older = HopModeHistory(reviews: [review(1, .accepted, .unknown, title: "Old")], candidateID: movement, analysisID: analysis)
        #expect(older.entries.isEmpty && older.current == nil)
    }

    @Test func recentNamesAreTheNewestFirstEachOnce() {
        let reviews = [other(1, "케이블카"), other(2, "인력거", candidate: UUID()), other(3, "Gondola", candidate: UUID()),
                       other(4, "케이블카", candidate: UUID()), other(5, "gondola"), review(6, .accepted, .unknown, title: "Old"),
                       review(7, .accepted, .rail, title: "기차·지하철")]
        #expect(RecallOtherMode.recentNames(reviews) == ["gondola", "케이블카", "인력거"])
        #expect(RecallOtherMode.recentNames(reviews, limit: 2) == ["gondola", "케이블카"])
        #expect(RecallOtherMode.recentNames([]).isEmpty)
    }

    /// A 기타 move is joined straight between its two ends, drawn on this Mac: never a road task, never
    /// a "?", and never sent to the road router.
    @Test func aNamedMoveIsJoinedStraightAndNeverLookedUpOnRoads() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "A.jpg", time: "2026:06:14 00:00:00", coordinate: (0, 0))
        _ = try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.02))
        _ = try helper.photo(fixture, "C.jpg", time: "2026:06:14 03:05:00", coordinate: (0, 20))
        _ = try helper.photo(fixture, "D.jpg", time: "2026:06:14 03:10:00", coordinate: (0, 20.02))
        let (library, trip) = try await helper.trip(fixture)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let move = try #require(analysis.movements.first { movement in
            let longitudes = movement.pointIDs.compactMap { byID[$0]?.coordinate.longitude }
            return (longitudes.max() ?? 0) - (longitudes.min() ?? 0) > 10
        })
        // Without a choice the long fast jump is read as a flight (the map's arc).
        let automatic = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
        #expect(automatic.flying.contains(move.id))
        _ = try await library.reviewTripCandidate(tripID: trip.trip.id, analysisID: analysis.id, candidateID: move.id,
            decision: .accepted, title: "케이블카", mode: .unknown, reason: RecallOtherMode.reason)
        let plan = try await library.prepareOnlineRecallRoadRouting(tripID: trip.trip.id)
        let own = plan.requests.filter { $0.movementID == move.id }
        #expect(own.count == 1)
        let request = try #require(own.first)
        #expect(request.isOther && request.mode == .unknown && request.humanSelectedMode && request.points.count == 2)
        #expect(!plan.unrouted.contains { $0.movementID == move.id } && !plan.flying.contains(move.id))
        // One leg drawn here, no road leg.
        #expect(RecallDirectionsQueue.legIDs(request, mode: request.mode) == ["\(request.id):Unknown:local"])
        // The road plan reads the choice and asks no road task for it.
        let modes = try await library.acceptedRecallMovementModes(workspace: workspace)
        #expect(modes[move.id] == .unknown)
        let roads = try RecallRoadRoutingPlan(workspace: workspace, acceptedModes: modes)
        #expect(!roads.tasks.contains { $0.movementID == move.id })
        // The name is kept in the hop's history, read back from the library.
        let reviews = try await library.tripReviews()
        let history = HopModeHistory(reviews: reviews, candidateID: move.id, analysisID: analysis.id)
        #expect(history.current == .unknown && history.currentName == "케이블카")
        #expect(RecallOtherMode.recentNames(reviews) == ["케이블카"])
    }

    /// A 기타 line (owner-named, mode `.unknown`) is a run of its own with its own mode, short or long, and is
    /// never joined into the walk on either side; a photo link of unknown mode is still a gap as before.
    @Test func aNamedOtherLineIsARunOfItsOwnBetweenWalks() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func point(_ longitude: Double) throws -> GeoCoordinate { try GeoCoordinate(latitude: 0, longitude: longitude) }
        func segment(_ id: String, _ mode: TravelMode?, from: Double, to: Double, minutes: (Double, Double), named: Bool = false) throws -> RecallModeSegment {
            .init(id: id, mode: mode, dayKey: "d1", start: start.addingTimeInterval(minutes.0 * 60), end: start.addingTimeInterval(minutes.1 * 60),
                geometry: [try point(from), try point(to)], ownerNamed: named)
        }
        // About 300 m of cable car between two walks.
        let short = RecallMapBuilder.modeRuns([
            try segment("walk-1", .walking, from: 0, to: 0.002, minutes: (0, 10)),
            try segment("other", .unknown, from: 0.002, to: 0.0047, minutes: (10, 14), named: true),
            try segment("walk-2", .walking, from: 0.0047, to: 0.006, minutes: (14, 20)),
        ])
        #expect(short.map(\.segmentIDs) == [["walk-1"], ["other"], ["walk-2"]])
        #expect(short.map(\.mode) == [.walking, .unknown, .walking])
        // About 3 km of it: the same, its own run.
        let long = RecallMapBuilder.modeRuns([
            try segment("walk-1", .walking, from: 0, to: 0.002, minutes: (0, 10)),
            try segment("other", .unknown, from: 0.002, to: 0.029, minutes: (10, 25), named: true),
            try segment("walk-2", .walking, from: 0.029, to: 0.03, minutes: (25, 30)),
        ])
        #expect(long.map(\.segmentIDs) == [["walk-1"], ["other"], ["walk-2"]])
        #expect(long[1].mode == .unknown && long[1].meters > 2_500)
        // The same short line without the owner's name is an unknown link: it bridges the walk as before.
        let link = RecallMapBuilder.modeRuns([
            try segment("walk-1", .walking, from: 0, to: 0.002, minutes: (0, 10)),
            try segment("link", .unknown, from: 0.002, to: 0.0047, minutes: (10, 14)),
            try segment("walk-2", .walking, from: 0.0047, to: 0.006, minutes: (14, 20)),
        ])
        #expect(link.map(\.segmentIDs) == [["walk-1", "link", "walk-2"]])
        // The direction marks keep the 기타 part's mode; an unnamed unknown part has none.
        #expect(RecallRouteDirection.Part(geometry: [], mode: .unknown, ownerNamed: true).mode == .unknown)
        #expect(RecallRouteDirection.Part(geometry: [], mode: .unknown).mode == nil)
    }
}
