import Foundation

/// An editorial reference; it does not move photographs or assert that the traveler boarded.
public struct JournalRouteAttachment: Hashable, Sendable {
    public let routeID: UUID
    public let cellID: UUID
    public init(routeID: UUID, cellID: UUID) { self.routeID = routeID; self.cellID = cellID }
}

public struct JournalRouteAttachmentGroup: Identifiable, Sendable {
    public struct Target: Identifiable, Sendable {
        public let id: JournalRouteAttachment
        public let blockNumber: Int
        public let title: String
        public let matchingPhotoCount: Int
    }
    public var id: UUID { route.id }
    public enum Basis: Sendable { case terminalWindow, routeObservation }
    public let basis: Basis
    public let route: JournalRouteSource
    public let targets: [Target]

    static func candidates(revision: JournalRevision, fresh: JournalSources, observations: [TrackObservation]) throws -> [Self] {
        let routes = fresh.routes ?? []
        guard !routes.isEmpty else { return [] }
        let cells = try JournalNotebook(revision: revision).cells
        var cellForPhoto = [UUID: Int]()
        for (i, cell) in cells.enumerated() {
            for photo in cell.photoIDs { cellForPhoto[photo] = i }
        }
        let oldPhotos = Dictionary(revision.sources.photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentPhotos = Dictionary(fresh.photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var evidence = [UUID: UUID]()
        for point in observations where point.origin == .photoGPS && (point.accuracyMeters ?? 0) <= 200 {
            guard let id = point.recallPhotoID, cellForPhoto[id] != nil, let photo = currentPhotos[id],
                  photo.coordinate == point.coordinate, photo.time == point.timestamp else { continue }
            evidence[point.id] = id
        }
        var groups = [Self]()
        for route in routes.sorted(by: { ($0.start, $0.end, $0.id.uuidString) < ($1.start, $1.end, $1.id.uuidString) }) {
            try Task.checkCancellation()
            var counts = [Int: Int]()
            let ids: Set<UUID>, basis: Basis
            if route.ferryAnchorReviewID != nil {
                guard route.ferryAnchorReviewID == route.id, let window = route.ferryPhotoWindow else { continue }
                ids = Set(window.photoIDs); basis = .terminalWindow
            } else {
                // Only suggest photos actually used in this reviewed geometry; a nearby time does not qualify.
                guard route.kind != .pinnedConstraint, !route.parts.isEmpty,
                      route.parts.allSatisfy({ $0.state != .unknown && ($0.geometry?.count ?? 0) >= 2 }),
                      !route.parts.contains(where: { $0.notes.contains(FlightGeometry.Kind.greatCircleFallback.rawValue) }) else { continue }
                ids = Set(route.observationIDs.compactMap { evidence[$0] }); basis = .routeObservation
            }
            for id in ids {
                guard let i = cellForPhoto[id], !cells[i].routeIDs.contains(route.id),
                      let old = oldPhotos[id], let now = currentPhotos[id], old == now, now.manualAnchor == nil,
                      now.locationBasis == .embedded, let time = now.time, route.start <= time, time <= route.end else { continue }
                if basis == .terminalWindow, time == route.start || time == route.end { continue }
                counts[i, default: 0] += 1
            }
            let targets = counts.keys.sorted().map { i in
                Target(id: .init(routeID: route.id, cellID: cells[i].id), blockNumber: i + 1,
                       title: cells[i].title, matchingPhotoCount: counts[i, default: 0])
            }
            if !targets.isEmpty { groups.append(.init(basis: basis, route: route, targets: targets)) }
        }
        return groups
    }
}
