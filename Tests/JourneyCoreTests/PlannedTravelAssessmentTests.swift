import Foundation
import Testing
@testable import JourneyCore

struct PlannedTravelAssessmentTests {
    func setup(_ fixture: ArchiveFixture, gap: Double = 50, missingTime: Bool = false) async throws -> (LibrarySession, ItineraryRevision, NetworkDataset) {
        let (library, original, dataset) = try await PlannedRouteTests().setup(fixture)
        var items = original.items.map(\.draft)
        items[1].start = missingTime ? nil : items[0].end!.addingTimeInterval(gap)
        items[1].end = items[1].start?.addingTimeInterval(300)
        let plan = try await library.saveItinerary(tripID: original.tripID, expectedRevisionID: original.id, items: items)
        return (library, plan, dataset)
    }
    func select(_ library: LibrarySession, _ plan: ItineraryRevision, _ dataset: NetworkDataset) async throws -> PlannedRouteProposal {
        let proposal = try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
            datasetID: dataset.id, mode: .walking,
            timeAssumptions: PlannedRouteTimeAssumptions(minimumMetersPerSecond: 0.8, maximumMetersPerSecond: 1.5, additionalSeconds: 30), maximumSnapDistance: 10)
        _ = try await library.reviewPlannedRoute(proposalID: proposal.id, pathID: try #require(proposal.options.first?.id), expectedReviewID: nil, reason: "합성 계획 경로 선택")
        return proposal
    }
    @Test func selectedRangesDistinguishInsufficientConditionalAndFitsWithoutWrites() async throws {
        for (gap, status) in [(50.0, PlannedTravelStatus.insufficientTime), (450.0, .rangeDependent), (1000.0, .fitsAssumptions)] {
            let fixture = try ArchiveFixture(); defer { fixture.clean() }
            let (library, plan, dataset) = try await setup(fixture, gap: gap)
            let proposal = try await select(library, plan, dataset)
            let database = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
            let before = try database.rows("SELECT payload FROM entities ORDER BY rowid")
            let report = try await library.plannedTravelAssessment(tripID: plan.tripID)
            let leg = try #require(report.legs.first)
            #expect(report.itineraryRevisionID == plan.id && report.legs.count == 1)
            #expect(leg.status == status && leg.availableSeconds == gap)
            #expect(leg.duration == proposal.options.first?.duration && leg.proposalID == proposal.id)
            #expect(leg.fromItemID == plan.items[0].id && leg.toItemID == plan.items[1].id)
            #expect(leg.unknownReason == nil && !leg.involvesOptionalItem)
            #expect(try database.rows("SELECT payload FROM entities ORDER BY rowid") == before)
            #expect(try await library.snapshot().temporal.points.isEmpty)
            let reopened = try LibrarySession.open(at: fixture.library)
            #expect(try await reopened.plannedTravelAssessment(tripID: plan.tripID).legs.first?.status == status)
        }
    }
    @Test func comparisonUsesExactSecondsAndBothBounds() {
        let duration = PlannedRouteDuration(minimumSeconds: 300, maximumSeconds: 600)
        #expect(PlannedTravelChecks.status(availableSeconds: -1, duration: duration) == .insufficientTime)
        #expect(PlannedTravelChecks.status(availableSeconds: 299.999, duration: duration) == .insufficientTime)
        #expect(PlannedTravelChecks.status(availableSeconds: 300, duration: duration) == .rangeDependent)
        #expect(PlannedTravelChecks.status(availableSeconds: 599.999, duration: duration) == .rangeDependent)
        #expect(PlannedTravelChecks.status(availableSeconds: 600, duration: duration) == .fitsAssumptions)
        #expect(PlannedTravelChecks.status(availableSeconds: .nan, duration: duration) == .unknown)
    }
    @Test func onlyLatestHumanDecisionCountsAcrossRecalculationsAndUnknown() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, plan, dataset) = try await setup(fixture)
        #expect(try await library.plannedTravelAssessment(tripID: plan.tripID).legs.first?.unknownReason == .noSelectedRoute)
        let selected = try await select(library, plan, dataset)
        _ = try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: plan.items[0].id, toItemID: plan.items[1].id,
            datasetID: dataset.id, mode: .walking,
            timeAssumptions: PlannedRouteTimeAssumptions(minimumMetersPerSecond: 1.5, maximumMetersPerSecond: 1.5, additionalSeconds: 0), maximumSnapDistance: 10)
        #expect(try await library.plannedTravelAssessment(tripID: plan.tripID).legs.first?.proposalID == selected.id)
        let review = try #require(try await library.plannedRoutingSnapshot().selection(itineraryRevisionID: plan.id, fromItemID: plan.items[0].id, toItemID: plan.items[1].id)?.review)
        _ = try await library.reviewPlannedRoute(proposalID: selected.id, pathID: nil, expectedReviewID: review.id, reason: "미확인으로 되돌림")
        let leg = try #require(try await library.plannedTravelAssessment(tripID: plan.tripID).legs.first)
        #expect(leg.status == .unknown && leg.unknownReason == .markedUnknown && leg.duration == nil)
    }
    @Test func missingWindowsAndCoordinatesAndOptionalEndpointsRemainExplicit() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, plan, dataset) = try await setup(fixture, missingTime: true)
        _ = try await select(library, plan, dataset)
        #expect(try await library.plannedTravelAssessment(tripID: plan.tripID).legs.first?.unknownReason == .missingTimeWindow)
        var items = plan.items.map(\.draft); items[1].coordinate = nil; items[1].isOptional = true
        items.insert(ItineraryItemDraft(day: items[0].day, kind: .transport, title: "항공 메모"), at: 1)
        items.insert(ItineraryItemDraft(day: items[0].day, kind: .note, title: "사이의 메모"), at: 2)
        _ = try await library.saveItinerary(tripID: plan.tripID, expectedRevisionID: plan.id, items: items)
        let report = try await library.plannedTravelAssessment(tripID: plan.tripID)
        #expect(report.legs.count == 1 && report.legs.first?.involvesOptionalItem == true)
        #expect(report.legs.first?.unknownReason == .missingCoordinate)
    }
    @Test func changedTripPlanAndCorruptRawNeverReuseAConfidentAssessment() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, plan, dataset) = try await setup(fixture)
        _ = try await select(library, plan, dataset)
        let database = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try database.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("corrupt synthetic bytes".utf8)), .text(dataset.id.uuidString)])
        #expect(try await library.plannedTravelAssessment(tripID: plan.tripID).legs.first?.unknownReason == .unverifiedSource)
        try database.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data(PlannedRouteTests.xml.utf8)), .text(dataset.id.uuidString)])
        _ = try await library.saveTrip(id: plan.tripID, title: "제목만 고친 합성 계획", start: plan.tripStart, end: plan.tripEnd, timeZoneID: plan.timeZoneID, photoIDs: [], evidenceSourceIDs: [])
        #expect(try await library.plannedTravelAssessment(tripID: plan.tripID).legs.first?.unknownReason == .staleTrip)
        _ = try await library.saveItinerary(tripID: plan.tripID, expectedRevisionID: plan.id, items: plan.items.map(\.draft))
        #expect(try await library.plannedTravelAssessment(tripID: plan.tripID).legs.first?.unknownReason == .noSelectedRoute)
    }
    @Test func emptyPlanAndCancellationLeaveTheReadTransactionUsable() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "계획 비교 취소")
        let trip = try await library.saveTrip(title: "빈 합성 계획", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let empty = try await library.plannedTravelAssessment(tripID: trip.trip.id)
        #expect(empty.legs.isEmpty && empty.itineraryRevisionID == nil)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.plannedTravelAssessment(tripID: trip.trip.id)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        _ = try await library.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [])
        #expect(try await library.itineraryWorkspace(tripID: trip.trip.id).history.count == 1)
    }
    @Test func endpointsFollowSavedOrderAndNeverCrossDaysOrUseMemos() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, plan, _) = try await setup(fixture)
        var items = plan.items.map(\.draft); items[1].isOptional = true
        items.insert(ItineraryItemDraft(day: items[0].day, kind: .note, title: "메모"), at: 1)
        items.insert(ItineraryItemDraft(day: items[0].day, kind: .transport, title: "교통 메모"), at: 2)
        items += [ItineraryItemDraft(day: "2026-06-15", kind: .place, title: "다음날 하나"),
                  ItineraryItemDraft(day: "2026-06-15", kind: .reservation, title: "다음날 둘")]
        _ = try await library.saveItinerary(tripID: plan.tripID, expectedRevisionID: plan.id, items: items)
        let legs = try await library.plannedTravelAssessment(tripID: plan.tripID).legs
        #expect(legs.count == 2 && legs[0].involvesOptionalItem && !legs[1].involvesOptionalItem)
        #expect(legs[0].fromItemID == plan.items[0].id && legs[0].toItemID == plan.items[1].id)
        #expect(legs[1].day == "2026-06-15" && legs[1].fromTitle == "다음날 하나" && legs[1].toTitle == "다음날 둘")
    }
    @Test func oneCorruptDatasetDoesNotHideAnotherVerifiedLeg() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, plan, firstDataset) = try await setup(fixture)
        var items = plan.items.map(\.draft)
        let start = items[1].end!.addingTimeInterval(1000)
        items.append(ItineraryItemDraft(day: items[0].day, kind: .place, title: "세 번째 예정지", coordinate: items[0].coordinate, start: start, end: start.addingTimeInterval(300)))
        let current = try await library.saveItinerary(tripID: plan.tripID, expectedRevisionID: plan.id, items: items)
        _ = try await select(library, current, firstDataset)
        let file = fixture.root.appendingPathComponent("Independent-network.osm")
        let bytes = Data((PlannedRouteTests.xml + "\n").utf8); try bytes.write(to: file)
        let secondDataset = try await library.importNetwork(at: file, origin: .synthetic)
        #expect(secondDataset.id != firstDataset.id)
        let second = try await library.proposePlannedRoute(tripID: plan.tripID, fromItemID: current.items[1].id, toItemID: current.items[2].id,
            datasetID: secondDataset.id, mode: .walking,
            timeAssumptions: PlannedRouteTimeAssumptions(minimumMetersPerSecond: 0.8, maximumMetersPerSecond: 1.5, additionalSeconds: 30), maximumSnapDistance: 10)
        _ = try await library.reviewPlannedRoute(proposalID: second.id, pathID: try #require(second.options.first?.id), expectedReviewID: nil, reason: "독립 자료의 다음 구간")
        let database = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try database.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("invalid owned raw".utf8)), .text(firstDataset.id.uuidString)])
        let report = try await library.plannedTravelAssessment(tripID: plan.tripID)
        #expect(report.legs.count == 2 && report.legs[0].unknownReason == .unverifiedSource)
        #expect(report.legs[1].status == .fitsAssumptions && report.legs[1].unknownReason == nil)
        #expect(try await library.rawNetwork(datasetID: secondDataset.id) == bytes)
    }
    @Test func combinedWorkspaceBindsSelectionsAndAssessmentDuringConcurrentReviews() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (reader, plan, dataset) = try await setup(fixture)
        let proposal = try await select(reader, plan, dataset)
        #expect(proposal.options.count >= 2)
        let initial = try #require(try await reader.plannedRoutingSnapshot().review(for: proposal.id))
        let writer = try LibrarySession.open(at: fixture.library)
        async let writes: Void = {
            var expected = initial.id
            for index in 0..<24 {
                let review = try await writer.reviewPlannedRoute(proposalID: proposal.id,
                    pathID: index % 3 == 0 ? nil : proposal.options[index % proposal.options.count].id,
                    expectedReviewID: expected, reason: "경쟁하는 합성 경로 검토 \(index)")
                expected = review.id
            }
        }()
        for _ in 0..<64 {
            let value = try await reader.plannedTravelWorkspace(tripID: plan.tripID)
            let selection = try #require(value.routing.selection(itineraryRevisionID: plan.id, fromItemID: plan.items[0].id, toItemID: plan.items[1].id))
            let leg = try #require(value.assessment.legs.first)
            #expect(leg.reviewID == selection.review.id && leg.proposalID == selection.proposal.id && leg.pathID == selection.review.pathID)
            if selection.review.pathID == nil { #expect(leg.unknownReason == .markedUnknown && leg.duration == nil) }
            else { #expect(leg.duration == selection.option?.duration) }
        }
        try await writes
        #expect(try await reader.plannedRoutingSnapshot().reviews.count == 25)
    }
}
