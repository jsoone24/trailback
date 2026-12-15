import Foundation

/// Separate from the sampled-track location preview: this never proposes GPS writes.
public struct FlightPhotoForecastDraft: Identifiable, Sendable {
    public let id: UUID
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let flightProposalID: UUID
    public let flightReviewID: UUID?
    public let flightEvidenceID: UUID
    public let evidenceDigest: String
    public let flightLabel: String
    public let departure: Date
    public let arrival: Date
    public let from: GeoCoordinate
    public let to: GeoCoordinate
    public let candidates: [FlightPhotoForecastCandidate]
    public let unknownTimePhotoIDs: [UUID]
    public let existingLocationCount: Int
    let previousRevisionIDs: [UUID: UUID]
}
