import Foundation

/// A human-approved display association. Does not enter PhotoLocationRevision,
/// track observations, geotag exports or route-reconstruction evidence.
public struct FlightPhotoForecastRevision: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let flightProposalID: UUID
    public let flightReviewID: UUID?
    public let flightEvidenceID: UUID
    public let evidenceDigest: String
    public let photoID: UUID
    public let correctedTime: Date
    public let clockRevisionID: UUID?
    public let metadataSignature: String
    public let forecast: FlightPhotoEndpointForecast
    public let enabled: Bool
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
}
