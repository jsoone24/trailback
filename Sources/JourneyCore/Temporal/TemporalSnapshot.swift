import Foundation

public struct TemporalSnapshot: Equatable, Sendable {
    public let sources: [EvidenceSource]
    public let points: [TrackObservation]
    public let clockRevisions: [ClockRevision]
    public let locationRevisions: [PhotoLocationRevision]
    public let intervals: [SemanticInterval]
    /// The latest revision of each photo, so asking for one photo does not search every revision of
    /// the library (a trip of thousands of photos asked once per photo).
    private let latestClock: [UUID: Int]
    private let latestLocation: [UUID: Int]
    private let latestRoutingLocation: [UUID: Int]

    public init(sources: [EvidenceSource], points: [TrackObservation], clockRevisions: [ClockRevision],
        locationRevisions: [PhotoLocationRevision], intervals: [SemanticInterval]) {
        self.sources = sources; self.points = points; self.clockRevisions = clockRevisions
        self.locationRevisions = locationRevisions; self.intervals = intervals
        var clock: [UUID: Int] = [:], location: [UUID: Int] = [:], routing: [UUID: Int] = [:]
        for (index, revision) in clockRevisions.enumerated() { clock[revision.photoID] = index }
        for (index, revision) in locationRevisions.enumerated() {
            location[revision.photoID] = index
            if revision.placeAssociationOnly != true { routing[revision.photoID] = index }
        }
        latestClock = clock; latestLocation = location; latestRoutingLocation = routing
    }
    public func clockRevision(for photoID: UUID) -> ClockRevision? { latestClock[photoID].map { clockRevisions[$0] } }
    public func clockParameters(for photoID: UUID) -> ClockParameters? { clockRevision(for: photoID)?.parameters }
    public func locationRevision(for photoID: UUID) -> PhotoLocationRevision? { latestLocation[photoID].map { locationRevisions[$0] } }
    func routingLocationRevision(for photoID: UUID) -> PhotoLocationRevision? { latestRoutingLocation[photoID].map { locationRevisions[$0] } }
    public func locationIsStale(for photoID: UUID) -> Bool {
        guard let location = locationRevision(for: photoID), location.manualAnchor == nil, location.estimate != nil else { return false }
        return location.clockRevisionID != clockRevision(for: photoID)?.id
    }
}
