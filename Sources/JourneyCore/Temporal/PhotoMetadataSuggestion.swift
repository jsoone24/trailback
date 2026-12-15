import Foundation

/// A review candidate, not a new sensor observation or a confirmed location.
public struct PhotoMetadataSuggestion: Codable, Equatable, Sendable, Identifiable {
    public enum Issue: String, Codable, Sendable { case missingLocation, suspectLocation, missingTime, missingTimeAndLocation }
    public struct Reference: Codable, Equatable, Sendable {
        public let photoID: UUID
        public let recordSHA256: String
        public let clockRevisionID: UUID?
        public let locationRevisionID: UUID?
        public let time: Date?
        public let coordinate: GeoCoordinate?
        public let placeName: String?
    }
    public let id: String
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let target: Reference
    public let references: [Reference]
    public let issue: Issue
    public let proposedCoordinate: GeoCoordinate?
    public let radiusMeters: Double?
    public let earliestReferenceTime: Date?
    public let latestReferenceTime: Date?
    public let similarityResultID: UUID?
    public let reasons: [String]
    public let method: String
    /// Sorted temporal neighbors with original GPS corroborating the target, not the proposed place.
    public var originalGPSContext: [Reference]? = nil
    public var hasConflictingCameraLocations: Bool { originalGPSContext?.isEmpty == false }

    public struct RepeatedFix: Codable, Equatable, Sendable {
        public let count: Int
        public let first, last: Reference
        public let recordDigest: String
    }
    public struct SimultaneousContext: Codable, Equatable, Sendable {
        public let targetNeighbors, comparisonNeighbors: [Reference]
        public let targetRun, comparisonRun: RepeatedFix?
    }
    public var simultaneousContext: SimultaneousContext? = nil

    /// The proposed reference photos repeat one fix, rather than independently locating the target.
    public var repeatedReferenceRun: RepeatedFix? = nil
    public var repeatedBracketRun: RepeatedFix? = nil
    static let repeatedBracketMethod = "repeated-gps-other-camera-bracket-v1"

    static let movingGPSMethod = "moving-camera-gps-comparison-v1"
    /// A located photo too far from the photos just before and after it to have been taken on this journey.
    static let impossibleExcursionMethod = "impossible-excursion-v1"
    /// One camera's repeated old position, contradicted by another camera that kept moving.
    static let frozenFixMethod = "frozen-fix-fusion-v1"
    /// A position the device itself recorded with an error of a kilometre or more.
    static let coarseFixMethod = "coarse-fix-v1"
    /// A single reading the same device could not have reached and returned from.
    static let spikeFixMethod = "spike-fix-v1"
    /// A single reading the same device went far aside to and came back from within minutes, while the
    /// readings either side stay close: possible to drive, but not with a photo at the turn.
    static let briefExcursionMethod = "brief-excursion-v1"
    public var isMovingGPSConflict: Bool { method == Self.movingGPSMethod }

    /// A smaller number alone does not make the comparison photos more precise.
    public func minimumRadiusKeepingSuggestion(at coordinate: GeoCoordinate?) -> Double? {
        guard let coordinate, coordinate == proposedCoordinate else { return nil }
        return radiusMeters
    }
}

public struct PhotoMetadataReviewRevision: Identifiable, Codable, Equatable, Sendable {
    public enum Decision: String, Codable, Sendable { case apply, deferReview, dismiss, restore }
    public let id: UUID
    public let suggestion: PhotoMetadataSuggestion
    public let decision: Decision
    public let reason: String
    public let locationRevisionID: UUID?
    public let clockRevisionID: UUID?
    public let createdAt: Date
    public let supersedesID: UUID?
}
