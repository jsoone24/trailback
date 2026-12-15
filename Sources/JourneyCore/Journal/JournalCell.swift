import Foundation

/// Editorial content and references, never a new capture time, GPS fix or traveled route.
public struct JournalCell: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case heading, event, photoGroup, note, movement }
    public enum Origin: String, Codable, Sendable { case human, sourceDraft }
    public let id: UUID
    public var kind: Kind
    public var title: String
    public var text: String
    public var photoIDs: [UUID]
    public var coverPhotoID: UUID?
    public var knowledgeIDs: [UUID]
    public var visitIDs: [UUID]
    public var routeIDs: [UUID]
    public var origin: Origin
    public var chapterReviewID: UUID?
    public struct LiveMemoSource: Codable, Equatable, Sendable {
        public let sessionID: UUID
        public let eventID: UUID
        public let capturedAt: Date
        public let isSimulated: Bool
    }
    public var liveMemoSource: LiveMemoSource?
    /// Set on a photo block the owner cut out of the day's photos (`JournalPhotoRuns`): it stays the
    /// owner's whatever it is named, even a name the itinerary gives its own blocks ("10:05", "사진").
    public var ownerRun: Bool? = nil
    /// How the map shows an owner's photo block: nil lets the app decide (photos taken at one place
    /// stand as one, `RecallPhotoStays`).
    public var mapPlacement: MapPlacement? = nil
    public enum MapPlacement: Codable, Equatable, Sendable {
        /// Every photo where it was recorded.
        case spread
        /// All the block's photos at one of them, chosen by the owner; routes leave from and reach it.
        case at(photoID: UUID)
    }
    public var acceptsPhotos: Bool { kind == .event || kind == .photoGroup || kind == .movement }
    /// The title as shown: a name the app gave a block ("사진") reads in the app's language; the stored title stays Korean.
    public var displayTitle: String {
        ["사진", "연결한 여행 자료", "새 사진 묶음", "시각 미확인"].contains(title) ? String(localized: String.LocalizationValue(title)) : title
    }

    public init(id: UUID = UUID(), kind: Kind, title: String = "", text: String = "", photoIDs: [UUID] = [],
        coverPhotoID: UUID? = nil, knowledgeIDs: [UUID] = [], visitIDs: [UUID] = [], routeIDs: [UUID] = [], origin: Origin = .human,
        chapterReviewID: UUID? = nil) {
        self.id=id;self.kind=kind;self.title=title;self.text=text;self.photoIDs=photoIDs;self.coverPhotoID=coverPhotoID
        self.knowledgeIDs=knowledgeIDs;self.visitIDs=visitIDs;self.routeIDs=routeIDs;self.origin=origin
        self.chapterReviewID = chapterReviewID
    }
}
