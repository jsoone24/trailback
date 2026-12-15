import Foundation
import Testing
@testable import JourneyCore

struct PlanningDiscoveryTests {
    func research(_ library: LibrarySession, tripID: UUID?, title: String = "Museum candidate", archived: Bool = false, text: String = "Retained museum source; hours unverified.", place: String = "Museum") async throws -> KnowledgeEntry {
        let captured = try await library.captureKnowledge(title: title, text: text, sourceURL: "https://example.org/museum")
        let initial = try #require(try await library.knowledgeSnapshot().items().first { $0.id == captured.id })
        _ = try await library.reviseKnowledge(itemID: captured.id, expectedRevisionID: initial.revision.id, title: title, notes: "Local candidate", classification: .researched, tripID: tripID, place: place, archived: archived, reason: "Synthetic research")
        return try #require(try await library.knowledgeSnapshot().items(includeArchived: true).first { $0.id == captured.id })
    }
    @Test func discoversUnselectedResearchWithExactSourceWithoutWriting() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, plan, _) = try await PlannedTravelAssessmentTests().setup(f)
        let candidate = try await research(library, tripID: plan.tripID)
        _ = try await research(library, tripID: nil, title: "Other museum")
        _ = try await research(library, tripID: plan.tripID, title: "Archived museum", archived: true)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
        let value = try await library.planningDiscovery(tripID: plan.tripID, day: plan.items[0].draft.day, query: "museum")
        #expect(value.candidates.count == 1)
        #expect(value.candidates.first?.id == candidate.id && value.candidates.first?.revisionID == candidate.revision.id)
        #expect(value.candidates.first?.sourceURL == candidate.capture.sourceURL)
        #expect(value.candidates.first?.excerpt.contains("Retained museum") == true)
        #expect(value.candidates.first?.coordinate == nil)
        #expect(value.tools.legs.first?.unknownReason == .noSelectedRoute)
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
        let reopened = try LibrarySession.open(at: f.library)
        #expect(try await reopened.planningDiscovery(tripID: plan.tripID, day: value.day, query: "museum").fingerprint == value.fingerprint)
    }
    @Test func linkedResearchIsExcludedAndResultsAreBoundedDeterministically() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, plan, _) = try await PlannedTravelAssessmentTests().setup(f)
        let linked = try await research(library, tripID: plan.tripID)
        var drafts = plan.items.map(\.draft); drafts[0].knowledgeIDs = [linked.id]
        let edited = try await library.saveItinerary(tripID: plan.tripID, expectedRevisionID: plan.id, items: drafts)
        for n in 0..<10 { _ = try await research(library, tripID: plan.tripID, title: "Museum \(n)") }
        let first = try await library.planningDiscovery(tripID: plan.tripID, day: edited.items[0].draft.day, query: "museum", limit: 3)
        let second = try await library.planningDiscovery(tripID: plan.tripID, day: first.day, query: "museum", limit: 3)
        #expect(first.candidates.count == 3 && first.omittedCandidateCount == 7)
        #expect(!first.candidates.contains { $0.id == linked.id })
        #expect(first.fingerprint == second.fingerprint)
    }
    @Test func toolAlternativesUseVerifiedNetworkAndRetainUnknownOnCorruption() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, plan, dataset) = try await PlannedTravelAssessmentTests().setup(f, gap: 450)
        let proposal = try await PlannedTravelAssessmentTests().select(library, plan, dataset)
        let value = try await library.planningDiscovery(tripID: plan.tripID, day: plan.items[0].draft.day, query: "museum")
        #expect(value.tools.legs.first?.status == .rangeDependent)
        #expect(!value.tools.alternatives.isEmpty)
        let evidence = try #require(value.tools.routeEvidence.first)
        #expect(evidence.id == proposal.id && evidence.datasetDigest == dataset.contentDigest)
        #expect(evidence.attribution == proposal.dataset.attribution && evidence.mode == .walking)
        #expect(evidence.timeAssumptions == proposal.timeAssumptions && evidence.proposalMethod == proposal.method)
        #expect(evidence.hasUsableTimeComparison)
        #expect(value.tools.alternatives.allSatisfy { $0.proposalID == proposal.id && $0.datasetDigest == dataset.contentDigest && $0.duration.minimumSeconds <= $0.duration.maximumSeconds })
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes = x'00'")
        let damaged = try await library.planningDiscovery(tripID: plan.tripID, day: value.day, query: "museum")
        #expect(damaged.tools.alternatives.isEmpty)
        #expect(damaged.tools.routeEvidence.first?.id == proposal.id)
        #expect(damaged.tools.routeEvidence.first?.hasUsableTimeComparison == false)
        #expect(damaged.tools.legs.first?.unknownReason == .unverifiedSource)
        #expect(damaged.fingerprint != value.fingerprint)
    }
    @Test func changedResearchRejectsOldCandidateAndInvalidScopeFails() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, plan, _) = try await PlannedTravelAssessmentTests().setup(f)
        let candidate = try await research(library, tripID: plan.tripID)
        let value = try await library.planningDiscovery(tripID: plan.tripID, day: plan.items[0].draft.day, query: "museum")
        _ = try await library.reviseKnowledge(itemID: candidate.id, expectedRevisionID: candidate.revision.id, title: "Changed museum", notes: "", classification: .researched, tripID: plan.tripID, reason: "Synthetic edit")
        await #expect(throws: (any Error).self) { try await library.validatePlanningDiscovery(value) }
        await #expect(throws: (any Error).self) { try await library.planningDiscovery(tripID: plan.tripID, day: "1900-01-01", query: "museum") }
        await #expect(throws: (any Error).self) { try await library.planningDiscovery(tripID: plan.tripID, day: value.day, query: " ") }
    }
    @Test func UnicodeBodyMatchKeepsBoundedRelevantQuote() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, plan, _) = try await PlannedTravelAssessmentTests().setup(f)
        let text = String(repeating: "before ", count: 100) + "ＭＵＳＥＵＭ clue" + String(repeating: " after", count: 100)
        let original = try await research(library, tripID: plan.tripID, title: "Unrelated title", text: text, place: "")
        let value = try await library.planningDiscovery(tripID: plan.tripID, day: plan.items[0].draft.day, query: "museum")
        let candidate = try #require(value.candidates.first)
        #expect(candidate.id == original.id && candidate.excerpt.contains("ＭＵＳＥＵＭ clue"))
        #expect(candidate.excerpt.count <= 400 && candidate.excerptTruncated)
        #expect(candidate.score == 1)
    }
    @Test func routeDecisionChangesInvalidateDiscoveryAndCancellationDoesNotWrite() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, plan, dataset) = try await PlannedTravelAssessmentTests().setup(f)
        _ = try await research(library, tripID: plan.tripID)
        let value = try await library.planningDiscovery(tripID: plan.tripID, day: plan.items[0].draft.day, query: "museum")
        _ = try await PlannedTravelAssessmentTests().select(library, plan, dataset)
        await #expect(throws: (any Error).self) { try await library.validatePlanningDiscovery(value) }
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
        let task = Task { try await library.planningDiscovery(tripID: plan.tripID, day: value.day, query: "museum") }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
        await #expect(throws: (any Error).self) { try await library.planningDiscovery(tripID: plan.tripID, day: value.day, query: "museum", limit: 9) }
    }

    @Test func singleOptionAndExplicitUnknownStillRetainDeclaredProposalEvidence() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, plan, _) = try await PlannedTravelAssessmentTests().setup(f, gap: 450)
        let xml = "<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.002'/><node id='3' lat='0.002' lon='0.002'/><way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way></osm>"
        let file = f.root.appendingPathComponent("Single-path.osm"); try Data(xml.utf8).write(to: file)
        let dataset = try await library.importNetwork(at: file, origin: .synthetic)
        let proposal = try await PlannedTravelAssessmentTests().select(library, plan, dataset)
        #expect(proposal.options.count == 1)
        let value = try await library.planningDiscovery(tripID: plan.tripID, day: plan.items[0].draft.day, query: "museum")
        #expect(value.tools.alternatives.isEmpty)
        #expect(value.tools.routeEvidence.first?.timeAssumptions == proposal.timeAssumptions)
        #expect(value.tools.routeEvidence.first?.mode == .walking)
        let current = try #require(try await library.plannedRoutingSnapshot().review(for: proposal.id))
        _ = try await library.reviewPlannedRoute(proposalID: proposal.id, pathID: nil, expectedReviewID: current.id, reason: "Synthetic Unknown")
        let unknown = try await library.planningDiscovery(tripID: plan.tripID, day: value.day, query: "museum")
        #expect(unknown.tools.legs.first?.unknownReason == .markedUnknown)
        #expect(unknown.tools.routeEvidence.first?.id == proposal.id && unknown.tools.routeEvidence.first?.hasUsableTimeComparison == false)
        #expect(unknown.tools.routeEvidence.first?.datasetDigest == dataset.contentDigest)
    }

}
