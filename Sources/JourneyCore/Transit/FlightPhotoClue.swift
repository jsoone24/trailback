import Foundation

/// A user's choice of one machine-read line, with no copied text or route inference.
public struct FlightPhotoClue: Codable, Equatable, Sendable {
    public let photoID: UUID
    public let resultID: UUID
    public let observationOrder: Int

    public init(photoID: UUID, resultID: UUID, observationOrder: Int) {
        self.photoID = photoID
        self.resultID = resultID
        self.observationOrder = observationOrder
    }
}
