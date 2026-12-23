import Foundation

public struct PhotoRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let sourceID: UUID
    public let relativePath: String
    public let fingerprint: FileFingerprint
    public let metadata: PhotoMetadata
    public let previewIssue: String?
    public let contentDigest: String?
    /// `isDirectory:` is given so no stat of the path is made for each read (`photos.days` asked for it once per photo, and on Windows a stat opens the file).
    public var filename: String { URL(fileURLWithPath: relativePath, isDirectory: false).lastPathComponent }

    public init(id: UUID, sourceID: UUID, relativePath: String, fingerprint: FileFingerprint, metadata: PhotoMetadata,
        previewIssue: String?, contentDigest: String?) {
        self.id = id; self.sourceID = sourceID; self.relativePath = relativePath; self.fingerprint = fingerprint
        self.metadata = metadata.droppingNoFix(); self.previewIssue = previewIssue.map(Self.ownerText); self.contentDigest = contentDigest
    }

    private enum CodingKeys: String, CodingKey { case id, sourceID, relativePath, fingerprint, metadata, previewIssue, contentDigest }
    /// A record kept before these checks reads back the way a new import writes it: a (0, 0)
    /// position is no position, and the preview problem is said in Korean.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(UUID.self, forKey: .id), sourceID: try values.decode(UUID.self, forKey: .sourceID),
            relativePath: try values.decode(String.self, forKey: .relativePath),
            fingerprint: try values.decode(FileFingerprint.self, forKey: .fingerprint),
            metadata: try values.decode(PhotoMetadata.self, forKey: .metadata),
            previewIssue: try values.decodeIfPresent(String.self, forKey: .previewIssue),
            contentDigest: try values.decodeIfPresent(String.self, forKey: .contentDigest))
    }

    /// What the owner reads when macOS read the photo's information but could not make its preview.
    public static let previewUnavailable = "사진 정보는 읽었지만 macOS가 미리보기를 만들지 못했습니다. 내보내기가 끝난 뒤 폴더를 다시 확인하거나, 이 형식(RAW 등)을 macOS가 지원하는지 확인하세요. 원본은 그대로입니다."
    static let legacyPreviewUnavailable = "macOS could read metadata but could not generate a preview. Re-scan after export completes or check RAW support."
    static func ownerText(_ issue: String) -> String { issue == legacyPreviewUnavailable ? previewUnavailable : issue }
}
