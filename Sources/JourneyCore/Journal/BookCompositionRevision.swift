import Foundation

public struct BookCompositionRevision: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let tripID: UUID
    public let composition: BookComposition
    public let createdAt: Date
    public let supersedesID: UUID?
}
