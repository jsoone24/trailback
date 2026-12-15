import Foundation

public struct FlightPhotoForecastCandidate: Identifiable, Equatable, Sendable {
    public var id: UUID { photoID }
    public let photoID: UUID
    public let filename: String
    public let correctedTime: Date
    public let clockRevisionID: UUID?
    public let metadataSignature: String
    public let forecast: FlightPhotoEndpointForecast
}
