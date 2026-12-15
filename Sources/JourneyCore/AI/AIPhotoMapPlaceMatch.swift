import Foundation

/// An unverified interpretation of a provided map candidate, never a measured location.
public struct AIPhotoMapPlaceMatch: Codable, Equatable, Sendable {
    public let candidateID: String
    public let reason: String
    public let evidenceIDs: [UUID]
    public let uncertainty: AIPhotoCorrelation.Hypothesis.Uncertainty
}
