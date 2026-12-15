import Foundation

public struct TripPhotoMoment: Identifiable, Codable, Equatable, Sendable {
    public enum LocationBasis: String, Codable, Sendable {
        case embedded, reviewedEstimate, humanAnchor, unknown
        public var displayName: String {
            switch self {
            case .embedded: "Embedded GPS · observed metadata"
            case .reviewedEstimate: "Reviewed archive estimate · inferred location"
            // Kept in Korean, as the other cases stay in their raw words: `ArchiveText.label` looks it up.
            case .humanAnchor: "직접 연결한 장소 · 사용자 기록, GPS 측정 아님"
            case .unknown: "Location unknown"
            }
        }
    }
    public var id: UUID { photoID }
    public let photoID: UUID
    public let time: Date?
    public let coordinate: GeoCoordinate?
    public let locationBasis: LocationBasis
    public let clockRevisionID: UUID?
    public let locationRevisionID: UUID?
    public let manualAnchor: ManualPhotoAnchor?
    public init(photoID: UUID, time: Date?, coordinate: GeoCoordinate?, locationBasis: LocationBasis, clockRevisionID: UUID?, locationRevisionID: UUID?, manualAnchor: ManualPhotoAnchor? = nil) {
        self.photoID = photoID; self.time = time; self.coordinate = coordinate; self.locationBasis = locationBasis
        self.clockRevisionID = clockRevisionID; self.locationRevisionID = locationRevisionID; self.manualAnchor = manualAnchor
    }
}
