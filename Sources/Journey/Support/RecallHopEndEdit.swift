import Foundation
import JourneyCore

extension RecallHopEndTarget {
    /// Whether the field lists a place it found for `query`. The point the field searches around stands
    /// for no place of this end (it can be the other end's), so the "지도에서 찍은 자리" entry never
    /// shows (a typed name renames the end where it is, and 지도에서 고르기 picks a point), and an end
    /// that stands nowhere is offered nothing before a name is typed: the airports and the name around
    /// the other end would put this end on the other.
    func lists(_ origin: RecallPlaceStopCandidate.Origin, query: String) -> Bool {
        origin != .mapPoint && (coordinate != nil || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
