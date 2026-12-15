import Foundation

public struct JournalChapterAIReference: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID { humanReviewID }
    public let jobID: UUID
    public let resultID: UUID
    public let humanReviewID: UUID
    public let inputFingerprint: String
    public let responseSHA256: String
    public let model: String
    public let modelDigest: String
    public let templateVersion: String
    public internal(set) var acceptedGroupIndices: [Int]? = nil
}

public struct AIChapterNotebookPreview: Sendable {
    public let includesAirportContext: Bool
    public let includesReviewedPlaces: Bool
    public let journalID: UUID
    public let expectedRevisionID: UUID
    public let notebook: JournalNotebook
    public let movedPhotoIDs: [UUID]
    public let unassignedPhotoIDs: [UUID]
    public let reference: JournalChapterAIReference
}
