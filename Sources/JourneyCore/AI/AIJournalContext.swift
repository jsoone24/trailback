import Foundation

/// Frozen journal references and human text, not newly observed scenes or confirmed visits.
public struct AIJournalContext: Codable, Equatable, Sendable {
    static let photoAssociationVersion = "journal-assistance-photo-links-v1"
    public struct Memory: Codable, Equatable, Sendable {
        public let excerpt: String
        public let excerptTruncated: Bool
    }
    public struct Photo: Codable, Equatable, Sendable {
        public let id: UUID
        public let time: Date?
        public let locationBasis: TripPhotoMoment.LocationBasis
        public let humanPlaceName: String?
    }
    public struct Research: Codable, Equatable, Sendable {
        public struct PhotoAssociation: Codable, Equatable, Sendable {
            public let linkRevisionID: UUID
            /// Empty means a previously linked item does not cover any selected photo.
            public let photoIDs: [UUID]
        }
        public let id: UUID
        public let revisionID: UUID
        public let title: String
        public let classification: KnowledgeClassification
        public let place: String
        public let excerpt: String
        public let excerptTruncated: Bool
        public let sourceHost: String?
        public var photoAssociation: PhotoAssociation? = nil
    }
    public struct Visit: Codable, Equatable, Sendable {
        public let id: UUID
        public let title: String
        public let start: Date
        public let end: Date
        public let method: String
        public let associationState: TravelEvidenceState
    }
    public struct Route: Codable, Equatable, Sendable {
        public let id: UUID
        public let title: String
        public let kind: JournalRouteSource.Kind
        public let start: Date
        public let end: Date
        public let modes: [String]
        public let hasUnknownParts: Bool
        public let associationState: TravelEvidenceState
    }
    public struct SceneNote: Codable, Equatable, Sendable {
        public let photoID: UUID
        public let resultID: UUID
        public let reviewID: UUID
        public let model: String
        public let originalSHA256: String
        public let excerpt: String
        public let excerptTruncated: Bool
    }
    public struct Counts: Codable, Equatable, Sendable {
        public let photos: Int
        public let research: Int
        public let visits: Int
        public let routes: Int
    }
    public let version: String
    public let journalID: UUID
    public let journalRevisionID: UUID
    public let tripID: UUID
    public let savedTripRevisionID: UUID
    public let tripTitle: String
    public let journalTitle: String
    public let day: String
    public let timeZoneID: String
    public let question: String
    public let allowSavedSources: Bool
    public let sourceWasStale: Bool
    public let savedSourceSignature: String
    public let currentSourceSignature: String?
    public let includesNarrative: Bool
    public let memory: Memory?
    public let availableCounts: Counts
    public let photos: [Photo]
    public let research: [Research]
    public let visits: [Visit]
    public let routes: [Route]
    public let sceneNotes: [SceneNote]

    public func canonicalData() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; encoder.dateEncodingStrategy = .millisecondsSince1970
        return try encoder.encode(self)
    }
}
