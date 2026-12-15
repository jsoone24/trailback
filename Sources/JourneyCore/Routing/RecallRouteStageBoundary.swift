import Foundation

/// A requested change of mode at a retained observation, not proof of a drop-off.
public struct RecallRouteStageBoundary: Codable, Equatable, Sendable {
    public let endObservationID: UUID
    public let mode: TravelMode

    public init(endObservationID: UUID, mode: TravelMode) {
        self.endObservationID = endObservationID
        self.mode = mode
    }
}
