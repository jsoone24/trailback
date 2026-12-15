import Foundation

public struct TripSnapshot: Sendable {
    public let revisions: [TripRevision]
    public let analyses: [TripAnalysis]
    public let reviews: [TripReviewRevision]

    public var trips: [TripRevision] {
        var latest: [UUID: TripRevision] = [:]
        for revision in revisions { latest[revision.trip.id] = revision }
        // A deleted trip's last revision says so: it is not one of the library's trips any more.
        return latest.values.filter { $0.removedAt == nil }.sorted { $0.trip.start == $1.trip.start ? $0.trip.id.uuidString < $1.trip.id.uuidString : $0.trip.start < $1.trip.start }
    }
    public func analysis(for revision: TripRevision) -> TripAnalysis? { analyses.last { $0.tripRevisionID == revision.id } }
    public func review(for candidateID: UUID, analysisID: UUID) -> TripReviewRevision? {
        reviews.last { $0.candidateID == candidateID && $0.analysisID == analysisID }
    }
}
