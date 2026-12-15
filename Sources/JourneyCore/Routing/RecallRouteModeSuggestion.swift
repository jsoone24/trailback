import Foundation

public struct RecallRouteModeSuggestion: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let mode: TravelMode
    public let alternatives: [TravelMode]
    public let observationIDs: [UUID]
    public let evidence: [RecallRouteModeEvidence]
    /// Brackets adjacent retained samples. Never an observed boarding/drop-off time.
    public let transitionWindow: DateInterval?
}
