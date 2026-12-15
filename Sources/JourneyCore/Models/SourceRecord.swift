import Foundation

public struct SourceRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let originalPath: String
    public var bookmark: Data
    public let libraryRelativePath: String?
    public let volumeID: String?
}
