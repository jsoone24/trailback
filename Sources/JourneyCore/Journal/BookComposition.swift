import Foundation

/// An editable composition, distinct from a frozen export. Blank/empty drafts are valid.
public struct BookComposition: Codable, Equatable, Sendable {
    public let title: String
    public let layout: BookLayout
    public let includesMap: Bool
    public let orderedJournalIDs: [UUID]
    public let selectedJournalIDs: Set<UUID>
    public let captions: [BookPhotoCaption]
    public var chapterIDs: [UUID] { orderedJournalIDs.filter { selectedJournalIDs.contains($0) } }

    public init(title: String, layout: BookLayout, includesMap: Bool, orderedJournalIDs: [UUID], selectedJournalIDs: Set<UUID>, captions: [BookPhotoCaption] = []) throws {
        guard title.utf8.count <= 1600, orderedJournalIDs.count <= 3660, selectedJournalIDs.count <= 180,
              Set(orderedJournalIDs).count == orderedJournalIDs.count,
              selectedJournalIDs.isSubset(of: Set(orderedJournalIDs)) else {
            throw BookExportError.invalid(String(localized: "책 제목은 1,600바이트 이내, 선택한 하루는 중복 없이 180개 이내로 저장하세요."))
        }
        self.title = title; self.layout = layout; self.includesMap = includesMap
        self.orderedJournalIDs = orderedJournalIDs; self.selectedJournalIDs = selectedJournalIDs
        guard captions.count <= BookSnapshot.photoLimit, Set(captions.map(\.id)).count == captions.count,
              captions.allSatisfy({ orderedJournalIDs.contains($0.journalID) }) else {
            let limit = BookSnapshot.photoLimit.formatted(.number.locale(AppLanguage.locale))
            throw BookExportError.invalid(String(localized: "책에 연결한 하루의 사진 설명만 중복 없이 \(String(describing: limit))개 이내로 저장하세요."))
        }
        self.captions = captions.sorted { $0.id < $1.id }
    }

    private enum CodingKeys: String, CodingKey { case title, layout, includesMap, orderedJournalIDs, selectedJournalIDs, captions }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(title: values.decode(String.self, forKey: .title), layout: values.decode(BookLayout.self, forKey: .layout),
            includesMap: values.decode(Bool.self, forKey: .includesMap), orderedJournalIDs: values.decode([UUID].self, forKey: .orderedJournalIDs),
            selectedJournalIDs: values.decode(Set<UUID>.self, forKey: .selectedJournalIDs), captions: values.decodeIfPresent([BookPhotoCaption].self, forKey: .captions) ?? [])
    }
}
