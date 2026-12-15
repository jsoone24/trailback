import Foundation

public struct RecallPhotoCluster: Identifiable, Equatable, Sendable {
    public let id: String
    public let coordinate: GeoCoordinate
    public let photos: [TripPhotoMoment]
}
