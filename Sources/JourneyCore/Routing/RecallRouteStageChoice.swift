import Foundation

public struct RecallRouteStageChoice: Codable, Equatable, Sendable {
    public let stageID: UUID
    public let pathID: UUID?
    public init(stageID: UUID, pathID: UUID?) { self.stageID = stageID; self.pathID = pathID }
}
