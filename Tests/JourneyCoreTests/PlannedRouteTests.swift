import Foundation
import Testing
@testable import JourneyCore

struct PlannedRouteTests {
    static let xml = "<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.002'/><node id='3' lat='0.002' lon='0.002'/><node id='4' lat='0.002' lon='0'/><way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way><way id='11'><nd ref='1'/><nd ref='4'/><nd ref='3'/><tag k='highway' v='residential'/></way></osm>"

    func setup(_ fixture: ArchiveFixture, unmatched: Bool = false) async throws -> (LibrarySession, ItineraryRevision, NetworkDataset) {
        let library = try LibrarySession.create(at: fixture.library, title: "Planned legs")
        let trip = try await library.saveTrip(title: "합성 미래 계획", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let from = ItineraryItemDraft(day: "2026-06-14", kind: .place, title: "계획한 출발지", coordinate: try GeoCoordinate(latitude: 0, longitude: 0),
            start: TripTests.start.addingTimeInterval(3600), end: TripTests.start.addingTimeInterval(7200))
        let to = ItineraryItemDraft(day: "2026-06-14", kind: .place, title: "계획한 도착지", coordinate: try GeoCoordinate(latitude: unmatched ? 3 : 0.002, longitude: unmatched ? 3 : 0.002),
            start: TripTests.start.addingTimeInterval(7250), end: TripTests.start.addingTimeInterval(8000))
        let plan = try await library.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [from, to])
        let file = fixture.root.appendingPathComponent("Planned-network.osm")
        try Data(Self.xml.utf8).write(to: file)
        let network = try await library.importNetwork(at: file, origin: .synthetic)
        return (library, plan, network)
    }

    @Test func networkAlternativesTimeAssumptionsAndHumanSelectionPersistAsIntentionsOnly() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, plan, network) = try await setup(fixture)
        let assumptions = PlannedRouteTimeAssumptions(minimumMetersPerSecond: 0.8, maximumMetersPerSecond: 1.5, additionalSeconds: 30)
        let proposal = try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
            datasetID: network.id, mode: .walking, timeAssumptions: assumptions, maximumSnapDistance: 10)
        #expect(proposal.itineraryRevisionID == plan.id && proposal.datasetDigest == network.contentDigest)
        #expect(proposal.fromItemID == plan.items[0].id && proposal.toItemID == plan.items[1].id)
        #expect(proposal.options.count >= 2 && proposal.options.count <= 3 && proposal.unknownReason == nil)
        let option = try #require(proposal.options.first)
        let direct = GeoMath.distance(try #require(plan.items[0].draft.coordinate), try #require(plan.items[1].draft.coordinate))
        #expect(option.path.geometry.count >= 3 && option.path.distanceMeters > direct * 1.2)
        #expect(abs(option.duration.minimumSeconds - (max(option.path.minimumDurationUnderProfile, option.path.distanceMeters / 1.5) + 30)) < 0.001)
        #expect(abs(option.duration.maximumSeconds - (max(option.path.minimumDurationUnderProfile, option.path.distanceMeters / 0.8) + 30)) < 0.001)
        let reused = try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
            datasetID: network.id, mode: .walking, timeAssumptions: assumptions, maximumSnapDistance: 10)
        #expect(reused.id == proposal.id)
        let selected = try await library.reviewPlannedRoute(proposalID: proposal.id, pathID: option.id, expectedReviewID: nil, reason: "내가 선택한 계획 경로")
        do {
            _ = try await library.reviewPlannedRoute(proposalID: proposal.id, pathID: nil, expectedReviewID: nil, reason: "경쟁하는 옛 편집")
            Issue.record("An obsolete review must not replace the current selection.")
        } catch ItineraryError.changed { }
        let unknown = try await library.reviewPlannedRoute(proposalID: proposal.id, pathID: nil, expectedReviewID: selected.id, reason: "아직 경로를 정하지 않음")
        let restored = try await library.reviewPlannedRoute(proposalID: proposal.id, pathID: option.id, expectedReviewID: unknown.id, reason: "계획 선택 복원")
        let reopened = try LibrarySession.open(at: fixture.library)
        let retained = try await reopened.plannedRoutingSnapshot()
        #expect(retained.proposals == [proposal] && retained.review(for: proposal.id)?.id == restored.id)
        #expect(restored.supersedesID == unknown.id && unknown.supersedesID == selected.id)
        #expect(try await reopened.itineraryWorkspace(tripID: plan.tripID).history.count == 1)
        #expect(try await reopened.snapshot().temporal.points.isEmpty)
        #expect(try await reopened.tripWorkspace(tripID: plan.tripID).observations.isEmpty)
        #expect(try await reopened.rawNetwork(datasetID: network.id) == Data(Self.xml.utf8))
        #expect(try Data(contentsOf: fixture.root.appendingPathComponent("Planned-network.osm")) == Data(Self.xml.utf8))
    }

    @Test func missingNetworkMatchStaysUnknownAndInvalidAssumptionsDoNotPersist() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, plan, network) = try await setup(fixture, unmatched: true)
        for assumptions in [
            PlannedRouteTimeAssumptions(minimumMetersPerSecond: 0, maximumMetersPerSecond: 1.5, additionalSeconds: 0),
            PlannedRouteTimeAssumptions(minimumMetersPerSecond: 2, maximumMetersPerSecond: 1, additionalSeconds: 0),
            PlannedRouteTimeAssumptions(minimumMetersPerSecond: 0.8, maximumMetersPerSecond: .nan, additionalSeconds: 0),
            PlannedRouteTimeAssumptions(minimumMetersPerSecond: 0.8, maximumMetersPerSecond: 4, additionalSeconds: 0)
        ] {
            await #expect(throws: (any Error).self) {
                try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
                    datasetID: network.id, mode: .walking, timeAssumptions: assumptions, maximumSnapDistance: 10)
            }
        }
        #expect(try await library.plannedRoutingSnapshot().proposals.isEmpty)
        let assumptions = PlannedRouteTimeAssumptions(minimumMetersPerSecond: 0.8, maximumMetersPerSecond: 1.5, additionalSeconds: 0)
        let proposal = try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
            datasetID: network.id, mode: .walking, timeAssumptions: assumptions, maximumSnapDistance: 10)
        #expect(proposal.options.isEmpty && proposal.unknownReason?.isEmpty == false)
        await #expect(throws: (any Error).self) {
            try await library.reviewPlannedRoute(proposalID: proposal.id, pathID: UUID(), expectedReviewID: nil, reason: "없는 대안")
        }
        #expect(try await library.plannedRoutingSnapshot().reviews.isEmpty)
    }

    @Test func changedPlanAndChangedRawNetworkRejectNewSelectionWithoutErasingHistory() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, plan, network) = try await setup(fixture)
        let assumptions = PlannedRouteTimeAssumptions(minimumMetersPerSecond: 0.8, maximumMetersPerSecond: 1.5, additionalSeconds: 0)
        let proposal = try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
            datasetID: network.id, mode: .walking, timeAssumptions: assumptions, maximumSnapDistance: 10)
        let option = try #require(proposal.options.first)
        var changed = plan.items.map(\.draft); changed[1].title = "고친 목적지 계획"
        _ = try await library.saveItinerary(tripID: plan.tripID, expectedRevisionID: plan.id, items: changed)
        await #expect(throws: (any Error).self) {
            try await library.reviewPlannedRoute(proposalID: proposal.id, pathID: option.id, expectedReviewID: nil, reason: "옛 계획의 경로")
        }
        let newProposal = try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
            datasetID: network.id, mode: .walking, timeAssumptions: assumptions, maximumSnapDistance: 10)
        #expect(newProposal.id != proposal.id && newProposal.itineraryRevisionID != proposal.itineraryRevisionID)
        let database = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try database.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("corrupt synthetic raw".utf8)), .text(network.id.uuidString)])
        await #expect(throws: (any Error).self) {
            try await library.reviewPlannedRoute(proposalID: newProposal.id, pathID: try #require(newProposal.options.first?.id), expectedReviewID: nil, reason: "손상된 원문")
        }
        #expect(try await library.plannedRoutingSnapshot().proposals.count == 2)
        #expect(try await library.plannedRoutingSnapshot().reviews.isEmpty)
    }

    @Test func mixedRoadSpeedLimitsAreAppliedPerEdgeRatherThanAsOneAggregateFloor() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, plan, _) = try await setup(fixture)
        let xml = "<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.002'/><node id='3' lat='0.002' lon='0.002'/><way id='10'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/><tag k='maxspeed' v='5'/></way><way id='11'><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/><tag k='maxspeed' v='50'/></way></osm>"
        let file = fixture.root.appendingPathComponent("Mixed-speed.osm"); try Data(xml.utf8).write(to: file)
        let network = try await library.importNetwork(at: file, origin: .synthetic)
        let proposal = try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
            datasetID: network.id, mode: .driving, timeAssumptions: PlannedRouteTimeAssumptions(minimumMetersPerSecond: 2, maximumMetersPerSecond: 10, additionalSeconds: 30), maximumSnapDistance: 10)
        let option = try #require(proposal.options.first)
        let corner = try GeoCoordinate(latitude: 0, longitude: 0.002)
        let slowDistance = GeoMath.distance(try #require(plan.items[0].draft.coordinate), corner)
        let fastDistance = GeoMath.distance(corner, try #require(plan.items[1].draft.coordinate))
        #expect(abs(option.duration.minimumSeconds - (slowDistance / (5 * DrivingTimingProfile.marginOverPostedSpeed / 3.6) + fastDistance / 10 + 30)) < 0.001)
        #expect(abs(option.duration.maximumSeconds - (slowDistance / (5 * DrivingTimingProfile.marginOverPostedSpeed / 3.6) + fastDistance / 2 + 30)) < 0.001)
    }

    @Test func independentlyOpenedSessionsReuseOneAtomicPlannedRequest() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, plan, network) = try await setup(fixture)
        let sessions = try (0..<8).map { _ in try LibrarySession.open(at: fixture.library) }
        let ids = try await withThrowingTaskGroup(of: UUID.self) { group in
            for session in sessions {
                group.addTask {
                    try await session.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
                        datasetID: network.id, mode: .walking,
                        timeAssumptions: PlannedRouteTimeAssumptions(minimumMetersPerSecond: 0.8, maximumMetersPerSecond: 1.5, additionalSeconds: 0), maximumSnapDistance: 10).id
                }
            }
            var result: [UUID] = []; for try await id in group { result.append(id) }; return result
        }
        #expect(Set(ids).count == 1)
        #expect(try await library.plannedRoutingSnapshot().proposals.count == 1)
    }

    @Test func cancelledCachedRequestRemainsCancelledWithoutNewHistory() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, plan, network) = try await setup(fixture)
        let assumptions = PlannedRouteTimeAssumptions(minimumMetersPerSecond: 0.8, maximumMetersPerSecond: 1.5, additionalSeconds: 0)
        _ = try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
            datasetID: network.id, mode: .walking, timeAssumptions: assumptions, maximumSnapDistance: 10)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
                datasetID: network.id, mode: .walking, timeAssumptions: assumptions, maximumSnapDistance: 10)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await library.plannedRoutingSnapshot().proposals.count == 1)
        #expect(try await library.plannedRoutingSnapshot().reviews.isEmpty)
    }

    @Test func selectionBelongsToTheLegAcrossRecomputedProposalsAndRejectsAnOldEditor() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, plan, network) = try await setup(fixture)
        let first = try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
            datasetID: network.id, mode: .walking, timeAssumptions: PlannedRouteTimeAssumptions(minimumMetersPerSecond: 0.8, maximumMetersPerSecond: 1.5, additionalSeconds: 0), maximumSnapDistance: 10)
        let selected = try await library.reviewPlannedRoute(proposalID: first.id, pathID: try #require(first.options.first?.id), expectedReviewID: nil, reason: "첫 계획 선택")
        let second = try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
            datasetID: network.id, mode: .walking, timeAssumptions: PlannedRouteTimeAssumptions(minimumMetersPerSecond: 1, maximumMetersPerSecond: 2, additionalSeconds: 0), maximumSnapDistance: 10)
        #expect(first.id != second.id)
        #expect(try await library.plannedRoutingSnapshot().reviews.last?.id == selected.id)
        #expect(try await library.plannedRoutingSnapshot().selection(itineraryRevisionID: plan.id, fromItemID: plan.items[0].id, toItemID: plan.items[1].id)?.proposal.id == first.id)
        let replacement = try await library.reviewPlannedRoute(proposalID: second.id, pathID: try #require(second.options.first?.id), expectedReviewID: selected.id, reason: "새 가정의 계획 경로 선택")
        #expect(replacement.supersedesID == selected.id)
        #expect(try await library.plannedRoutingSnapshot().selection(itineraryRevisionID: plan.id, fromItemID: plan.items[0].id, toItemID: plan.items[1].id)?.proposal.id == second.id)
        do {
            _ = try await library.reviewPlannedRoute(proposalID: first.id, pathID: nil, expectedReviewID: selected.id, reason: "옛 편집 창")
            Issue.record("An editor opened before another proposal was selected must conflict.")
        } catch ItineraryError.changed { }
        let unknown = try await library.reviewPlannedRoute(proposalID: first.id, pathID: nil, expectedReviewID: replacement.id, reason: "이 이동 구간은 미확인으로")
        #expect(unknown.supersedesID == replacement.id)
        #expect(try await library.plannedRoutingSnapshot().reviews.last?.pathID == nil)
        let final = try await library.plannedRoutingSnapshot().selection(itineraryRevisionID: plan.id, fromItemID: plan.items[0].id, toItemID: plan.items[1].id)
        #expect(final?.review.id == unknown.id && final?.option == nil)
    }
}
