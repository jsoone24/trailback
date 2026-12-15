import Foundation

/// Retained local research, never proof of availability, a visit, or a new coordinate inference.
public struct PlanningDiscoveryCandidate: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let revisionID: UUID
    public let title: String
    public let place: String
    public let coordinate: GeoCoordinate?
    public let sourceURL: String?
    public let classification: KnowledgeClassification
    public let excerpt: String
    public let excerptTruncated: Bool
    public let score: Int
}

public struct PlanningDiscoveryAlternative: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID { pathID }
    public let pathID: UUID
    public let proposalID: UUID
    public let fromItemID: UUID
    public let toItemID: UUID
    public let datasetID: UUID
    public let datasetDigest: String
    public let attribution: String
    public let duration: PlannedRouteDuration
    public let status: PlannedTravelStatus
}

/// Frozen proposal provenance shared by selected and alternative tool results.
/// Retaining this record alone does not establish a usable time comparison.
public struct PlanningDiscoveryRouteEvidence: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let datasetID: UUID
    public let datasetDigest: String
    public let attribution: String
    public let proposalMethod: String
    public let mode: RoadMode
    public let timeAssumptions: PlannedRouteTimeAssumptions
    public let hasUsableTimeComparison: Bool
}

/// Host-produced deterministic tool results. No model-computed time or geometry.
public struct PlanningDiscoveryTools: Codable, Equatable, Sendable {
    public let method: String
    public let legs: [PlannedTravelLeg]
    public let routeEvidence: [PlanningDiscoveryRouteEvidence]
    public let alternatives: [PlanningDiscoveryAlternative]
    public let overlaps: [[UUID]]
    public let unscheduledItemIDs: [UUID]
    public let omittedLegCount: Int
    public let omittedAlternativeCount: Int
    public let hasMoreOverlaps: Bool
}

public struct PlanningDiscoveryResult: Codable, Equatable, Sendable {
    public let version: String
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let itineraryRevisionID: UUID?
    public let day: String
    public let query: String
    public let limit: Int
    public let candidates: [PlanningDiscoveryCandidate]
    public let omittedCandidateCount: Int
    public let omittedResearchCount: Int
    public let tools: PlanningDiscoveryTools
    public private(set) var fingerprint = ""

    init(tripID: UUID, tripRevisionID: UUID, itineraryRevisionID: UUID?, day: String, query: String, limit: Int,
         candidates: [PlanningDiscoveryCandidate], omittedCandidateCount: Int, omittedResearchCount: Int, tools: PlanningDiscoveryTools) throws {
        version = "local-planning-discovery-v1"
        self.tripID = tripID; self.tripRevisionID = tripRevisionID; self.itineraryRevisionID = itineraryRevisionID
        self.day = day; self.query = query; self.limit = limit; self.candidates = candidates
        self.omittedCandidateCount = omittedCandidateCount; self.omittedResearchCount = omittedResearchCount; self.tools = tools
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; encoder.dateEncodingStrategy = .millisecondsSince1970
        fingerprint = AIContentDigest.sha256(try encoder.encode(self))
    }
}
