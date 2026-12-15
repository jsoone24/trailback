import Foundation

public struct LibraryManifest: Codable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let createdAt: Date
    public let formatVersion: Int
    init(title: String) {
        id = UUID()
        self.title = title
        createdAt = Date()
        formatVersion = 1
    }
}
