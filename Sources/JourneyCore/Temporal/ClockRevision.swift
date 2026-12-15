import Foundation

public struct ClockRevision: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let photoID: UUID
    public let parameters: ClockParameters?
    public let createdAt: Date
    public let reason: String
    public let supersedesID: UUID?
    public internal(set) var rawCompanion: RAWClockEvidence? = nil
}
