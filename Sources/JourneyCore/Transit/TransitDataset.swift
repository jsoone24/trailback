import Foundation

public struct TransitDataset: Identifiable, Codable, Sendable {
    public let id: UUID
    public let title: String
    public let importedAt: Date
    public let contentDigest: String
    public let fileDigests: [String: String]
    public let attribution: String
    public let licenseURL: String?
    public let timeZoneID: String
    public let stopCount: Int
    public let tripCount: Int
    public let warnings: [String]
}
