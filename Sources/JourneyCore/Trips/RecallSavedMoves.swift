import Foundation

/// The moves of a trip the owner saved in a given mode, as the map reads them: flights are drawn as
/// flights, train and ferry rides with no line of their own are unknown and straight, and walks, drives,
/// cycles and 기타 moves are never read as flights.
public enum RecallSavedMoves {
    /// The moves the owner saved as one of `modes`; with `other`, the 기타 moves too (`RecallOtherMode`).
    public static func intervals(analysis: TripAnalysis?, reviews: [TripReviewRevision], modes: Set<TravelMode>,
                                 other: Bool = false) -> [DateInterval] {
        guard let analysis else { return [] }
        let latest = Dictionary(reviews.filter { $0.analysisID == analysis.id }.map { ($0.candidateID, $0) },
            uniquingKeysWith: { _, newer in newer })
        return analysis.movements.filter { movement in
            guard let review = latest[movement.id] else { return false }
            return review.decision == .accepted && (modes.contains(review.mode) || other && RecallOtherMode.isOther(review)) && movement.end > movement.start
        }.map { DateInterval(start: $0.start, end: $0.end) }
    }

    public static func flights(analysis: TripAnalysis?, reviews: [TripReviewRevision]) -> [DateInterval] {
        intervals(analysis: analysis, reviews: reviews, modes: [.flight])
    }
    public static func rides(analysis: TripAnalysis?, reviews: [TripReviewRevision]) -> [DateInterval] {
        intervals(analysis: analysis, reviews: reviews, modes: [.rail, .ferry])
    }
    public static func onGround(analysis: TripAnalysis?, reviews: [TripReviewRevision]) -> [DateInterval] {
        intervals(analysis: analysis, reviews: reviews, modes: [.walking, .road, .cycling], other: true)
    }
}
