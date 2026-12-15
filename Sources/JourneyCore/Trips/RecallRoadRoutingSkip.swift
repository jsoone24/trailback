import Foundation

/// Why the automatic road/walking work plan leaves an interval uncomputed.
/// A skipped interval remains unknown; this never supplies a connector geometry.
public struct RecallRoadRoutingSkip: Identifiable, Sendable {
    public enum Reason: String, Sendable {
        /// `insufficientEvidence`: too few usable positions (or ones out of order); `tooManyPoints`:
        /// more than 2,000, a long recording the directions do not take.
        case insufficientEvidence, tooManyPoints, uncertainLocation, longGap, nearby, nonRoadOnly, roadTimeConflict
    }
    public var id: UUID { movementID }
    public let movementID: UUID
    public let reason: Reason
}
