import Foundation

/// Facts about a reference photo, never an estimate of the target's time or position.
public struct PhotoSimilarityReference: Identifiable, Codable, Equatable, Sendable {
    public enum TimeBasis: String, Codable, Sendable { case embedded, corrected, humanReported, inferred, unknown }
    public enum LocationBasis: String, Codable, Sendable { case embedded, reviewedEstimate, humanAnchor, unknown }
    public var id: UUID { photoID }
    public let photoID: UUID
    public let photoRecordSHA256: String
    public let previewSHA256: String
    public let clockRevisionID: UUID?
    public let locationRevisionID: UUID?
    public let correctedTime: Date?
    public let timeBasis: TimeBasis
    public let coordinate: GeoCoordinate?
    public let locationBasis: LocationBasis
    public let placeName: String?
    func validate() throws {
        guard [photoRecordSHA256,previewSHA256].allSatisfy(Self.validDigest),
              correctedTime?.timeIntervalSince1970.isFinite ?? true,
              (correctedTime == nil) == (timeBasis == .unknown),
              placeName.map({ !$0.isEmpty && $0.utf8.count <= 800 }) ?? true else { throw AIPhotoError.invalidContext }
        if let coordinate { _ = try GeoCoordinate(latitude:coordinate.latitude,longitude:coordinate.longitude) }
        guard coordinate == nil || locationBasis != .unknown else { throw AIPhotoError.invalidContext }
    }
    static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
