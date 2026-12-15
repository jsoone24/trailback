import Foundation
import Testing
@testable import JourneyCore

struct PlanningDiscoveryApplicationTests {
    func setup(_ fixture: ArchiveFixture) async throws -> (LibrarySession, ItineraryRevision, KnowledgeEntry, PlanningDiscoveryResult) {
        let (library, plan, dataset) = try await PlannedTravelAssessmentTests().setup(fixture, gap: 450)
        _ = try await PlannedTravelAssessmentTests().select(library, plan, dataset)
        let source = try await PlanningDiscoveryTests().research(library, tripID: plan.tripID)
        let result = try await library.planningDiscovery(tripID: plan.tripID, day: plan.items[0].draft.day, query: "museum")
        return (library, plan, source, result)
    }
    @Test func explicitCandidateSaveRetainsSourceAndExistingItemsAsIntentions() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, plan, source, result) = try await setup(f)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
        let draft = try await library.preparePlanningDiscoveryCandidate(result, candidateID: source.id)
        #expect(draft.title == source.revision.title && draft.coordinate == nil && draft.start == nil && draft.end == nil && draft.isOptional)
        #expect(draft.knowledgeIDs == [source.id])
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
        let saved = try await library.savePlanningDiscoveryCandidate(result, candidateID: source.id, item: draft)
        #expect(saved.items.count == plan.items.count + 1)
        #expect(Array(saved.items.prefix(plan.items.count)) == plan.items)
        #expect(saved.items.last?.knowledgeSources.first?.revisionID == source.revision.id)
        #expect(saved.items.last?.knowledgeSources.first?.sourceURL == source.capture.sourceURL)
        let reopened = try LibrarySession.open(at: f.library)
        #expect(try await reopened.itineraryWorkspace(tripID: plan.tripID).revision?.id == saved.id)
        #expect(try await reopened.snapshot().temporal.points.isEmpty)
        await #expect(throws: (any Error).self) { try await reopened.savePlanningDiscoveryCandidate(result, candidateID: source.id, item: draft) }
    }
    @Test func changedSourceOrSelectedRouteCannotBeAppliedFromOldDraft() async throws {
        for changeSource in [true, false] {
            let f = try ArchiveFixture(); defer { f.clean() }
            let (library, plan, source, result) = try await setup(f)
            let draft = try await library.preparePlanningDiscoveryCandidate(result, candidateID: source.id)
            if changeSource {
                _ = try await library.reviseKnowledge(itemID: source.id, expectedRevisionID: source.revision.id, title: "Changed museum", notes: "new source", classification: .researched, tripID: plan.tripID, reason: "Synthetic competing edit")
            } else {
                let selection = try #require(try await library.plannedRoutingSnapshot().selection(itineraryRevisionID: plan.id, fromItemID: plan.items[0].id, toItemID: plan.items[1].id))
                _ = try await library.reviewPlannedRoute(proposalID: selection.proposal.id, pathID: nil, expectedReviewID: selection.review.id, reason: "Synthetic competing choice")
            }
            let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
            let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
            await #expect(throws: (any Error).self) { try await library.savePlanningDiscoveryCandidate(result, candidateID: source.id, item: draft) }
            #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
            #expect(try await library.itineraryWorkspace(tripID: plan.tripID).revision?.id == plan.id)
        }
    }
    @Test func applicationCannotOverwriteAnExistingItemOrDropItsCandidateSource() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, plan, source, result) = try await setup(f)
        var draft = try await library.preparePlanningDiscoveryCandidate(result, candidateID: source.id)
        draft.knowledgeIDs = []
        await #expect(throws: (any Error).self) { try await library.savePlanningDiscoveryCandidate(result, candidateID: source.id, item: draft) }
        let collision = ItineraryItemDraft(id: plan.items[0].id, day: result.day, kind: .place, title: "Replacement", knowledgeIDs: [source.id])
        await #expect(throws: (any Error).self) { try await library.savePlanningDiscoveryCandidate(result, candidateID: source.id, item: collision) }
        await #expect(throws: (any Error).self) { try await library.preparePlanningDiscoveryCandidate(result, candidateID: UUID()) }
        #expect(try await library.itineraryWorkspace(tripID: plan.tripID).revision?.id == plan.id)
    }
    @Test func failedOrCancelledApplicationAddsNoPartialPlan() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, _, source, result) = try await setup(f)
        let draft = try await library.preparePlanningDiscoveryCandidate(result, candidateID: source.id)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
        try db.execute("CREATE TRIGGER discovery_plan_fail BEFORE INSERT ON entities WHEN NEW.kind='itineraryRevision' BEGIN SELECT RAISE(ABORT, 'authored failure'); END")
        await #expect(throws: (any Error).self) { try await library.savePlanningDiscoveryCandidate(result, candidateID: source.id, item: draft) }
        try db.execute("DROP TRIGGER discovery_plan_fail")
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
        let gate = AsyncStream<Void>.makeStream()
        let task = Task {
            for await _ in gate.stream { }
            return try await library.savePlanningDiscoveryCandidate(result, candidateID: source.id, item: draft)
        }
        task.cancel(); gate.continuation.finish()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
        _ = try await library.savePlanningDiscoveryCandidate(result, candidateID: source.id, item: draft)
    }
    @Test func addingCandidateDoesNotRefreshUnrelatedHistoricalResearchSnapshots() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, plan, source, _) = try await setup(f)
        let linked = try await PlanningDiscoveryTests().research(library, tripID: plan.tripID, title: "Linked museum")
        var items = plan.items.map(\.draft); items[0].knowledgeIDs = [linked.id]
        let withLink = try await library.saveItinerary(tripID: plan.tripID, expectedRevisionID: plan.id, items: items)
        _ = try await library.reviseKnowledge(itemID: linked.id, expectedRevisionID: linked.revision.id, title: "Changed linked museum", notes: "Changed outside the planner", classification: .researched, tripID: plan.tripID, reason: "Synthetic source revision")
        let result = try await library.planningDiscovery(tripID: plan.tripID, day: items[0].day, query: "museum")
        let draft = try await library.preparePlanningDiscoveryCandidate(result, candidateID: source.id)
        let saved = try await library.savePlanningDiscoveryCandidate(result, candidateID: source.id, item: draft)
        #expect(Array(saved.items.prefix(withLink.items.count)) == withLink.items)
        #expect(saved.items.first?.knowledgeSources.first?.revisionID == linked.revision.id)
        #expect(try await library.itineraryWorkspace(tripID: plan.tripID).staleResearchIDs.contains(linked.id))
    }

}
