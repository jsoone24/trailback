import Foundation

/// Human writing for one photo in one book chapter, never original metadata.
public struct BookPhotoCaption: Identifiable, Codable, Equatable, Sendable {
    public var id: String { journalID.uuidString + "/" + photoID.uuidString }
    public let journalID: UUID
    public let photoID: UUID
    public let text: String
    public static func accepts(_ text: String) -> Bool {
        text.utf8.count <= 1600 && text.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) || "\n\r\t".unicodeScalars.contains($0) }
    }

    public init(journalID: UUID, photoID: UUID, text: String) throws {
        guard Self.accepts(text) else {
            throw BookExportError.invalid(String(localized: "사진 설명은 1,600바이트 이내로 입력하세요. 줄바꿈·탭 외의 제어 문자는 사용할 수 없습니다."))
        }
        self.journalID = journalID; self.photoID = photoID; self.text = text
    }
    private enum CodingKeys: String, CodingKey { case journalID, photoID, text }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(journalID: values.decode(UUID.self, forKey: .journalID), photoID: values.decode(UUID.self, forKey: .photoID), text: values.decode(String.self, forKey: .text))
    }
}
