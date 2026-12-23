import Foundation

/// Rebuilt from current saved reviews; no persistent cache, model call or original-image read.
public struct PhotoContentIndex: Equatable, Sendable {
    public static let empty = PhotoContentIndex(documents: [], excludedDescriptionCount: 0)
    private let byPhotoID: [UUID: PhotoContentDocument]
    public let excludedDescriptionCount: Int
    public let historyUnavailable: Bool
    public var count: Int { byPhotoID.count }

    init(documents: [PhotoContentDocument], excludedDescriptionCount: Int, historyUnavailable: Bool = false) {
        self.byPhotoID = documents.reduce(into: [:]) { $0[$1.photoID] = $1 }
        self.excludedDescriptionCount = excludedDescriptionCount
        self.historyUnavailable = historyUnavailable
    }

    public var documents: [PhotoContentDocument] { Array(byPhotoID.values) }
    public func document(for photoID: UUID) -> PhotoContentDocument? { byPhotoID[photoID] }
    public func matches(photoID: UUID, query: String) -> Bool { byPhotoID[photoID]?.matches(query) == true }
}
