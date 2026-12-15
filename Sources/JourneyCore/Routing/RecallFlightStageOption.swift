import Foundation

/// A source-bound flight option. Sample gaps remain separate; an endpoint-only
/// great-circle forecast is never promoted to a recorded aircraft trajectory.
public struct RecallFlightStageOption: Identifiable, Sendable {
    public var id: UUID { proposal.id }
    public let label: String
    public let proposal: FlightRouteProposal
    public let latestReviewID: UUID?
    public var needsUncertaintyAcknowledgement: Bool {
        proposal.geometry.kind == .greatCircleFallback || !proposal.geometry.gaps.isEmpty
    }
    public func matchesComputation(_ other: Self) throws -> Bool {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let geometry = try encoder.encode(proposal.geometry), otherGeometry = try encoder.encode(other.proposal.geometry)
        return proposal.requestSignature == other.proposal.requestSignature &&
            proposal.analysisID == other.proposal.analysisID && proposal.analysisSignature == other.proposal.analysisSignature &&
            proposal.evidenceID == other.proposal.evidenceID && proposal.evidenceDigest == other.proposal.evidenceDigest &&
            proposal.observations == other.proposal.observations && proposal.sourceDigests == other.proposal.sourceDigests &&
            proposal.fitsEvidenceBounds == other.proposal.fitsEvidenceBounds &&
            geometry == otherGeometry
    }
}
