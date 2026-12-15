import Foundation

public enum EvidenceKind: String, Codable, CaseIterable, Sendable { case gpx, googleTimeline, photoGPS, photoLocations
    public var isPhotoEvidence: Bool { self == .photoGPS || self == .photoLocations }
}

public struct EvidenceSource: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let kind: EvidenceKind
    public let contentDigest: String
    public let importedAt: Date
    public let pointCount: Int
    public let warnings: [String]
}

public struct ImportedEvidence: Sendable {
    public let source: EvidenceSource
    public let points: [TrackObservation]
    public let rawData: Data
    public let intervals: [SemanticInterval]
}
