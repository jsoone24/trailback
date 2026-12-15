import Foundation

/// Human-entered document or personal-statement fields, not verified boarding or operation.
public struct FlightEvidenceAnnotation: Codable, Sendable {
    public let label: String
    public let departure: Date
    public let arrival: Date
    public let from: GeoCoordinate
    public let to: GeoCoordinate
    public let attribution: String
    public init(label: String, departure: Date, arrival: Date, from: GeoCoordinate, to: GeoCoordinate, attribution: String) {
        self.label = label; self.departure = departure; self.arrival = arrival; self.from = from; self.to = to; self.attribution = attribution
    }
}
public struct FlightEvidence: Identifiable, Codable, Sendable {
    public enum Basis: String, Codable, Sendable { case document, humanStatement }
    public let id: UUID
    public let tripID: UUID
    public let filename: String
    public let sourceDigest: String
    public let bundleDigest: String
    public let annotation: FlightEvidenceAnnotation
    public let createdAt: Date
    public var basis: Basis? = nil
    public var photoClue: FlightPhotoClue? = nil
    public var sourceBasis: Basis { basis ?? .document }
}
public struct FlightRouteProfile: Codable, Sendable {
    public let maximumGapSeconds: Double
    public let maximumSpeedMetersPerSecond: Double
    public let maximumAccuracyMeters: Double
    public let endpointRadiusMeters: Double
    public let endpointTimeToleranceSeconds: Double
}
public struct FlightRouteProposal: Identifiable, Codable, Sendable {
    public let id: UUID
    public let tripID: UUID
    public let analysisID: UUID
    public let analysisSignature: String
    public let evidenceID: UUID
    public let evidenceDigest: String
    public let geometry: FlightGeometry
    public let observations: [TrackObservation]
    public let sourceDigests: [String: String]
    public let profile: FlightRouteProfile
    public let fitsEvidenceBounds: Bool
    public let assumptions: [String]
    public let requestSignature: String
    public let createdAt: Date
}
public struct FlightRouteReview: Identifiable, Codable, Sendable {
    public let id: UUID
    public let proposalID: UUID
    public let keep: Bool
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
}
public struct FlightRouteSnapshot: Sendable {
    public let evidence: [FlightEvidence]
    public let proposals: [FlightRouteProposal]
    public let reviews: [FlightRouteReview]
    public func review(for proposalID: UUID) -> FlightRouteReview? { reviews.last { $0.proposalID == proposalID } }
}
