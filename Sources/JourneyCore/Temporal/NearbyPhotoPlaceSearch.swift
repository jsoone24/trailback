import Foundation

/// Local map names near one coordinate; not a location correction or visit claim.
public struct NearbyPhotoPlaceSearch: Sendable {
    public struct Match: Identifiable, Sendable {
        public var id: String { place.id }
        public let place: PhotoMapPlaceReference
        public let distanceMeters: Double
        public let sourceTitle: String
    }

    public let radiusMeters: Double
    public let matches: [Match]
    public let checkedSources: Int
    public let unavailableSources: Int
    public let deferredSources: Int

    struct Accumulator {
        private struct Key: Equatable {
            let objectKey: String
            let name: String
            let category: String
            let coordinate: GeoCoordinate
            // OSM copies share node IDs; other datasets need not.
            let namespace: UUID?
        }
        let center: GeoCoordinate
        let radius: Double
        let limit: Int
        private var entries: [(Key, Match)] = []
        var matches: [Match] { entries.map(\.1) }

        init(center: GeoCoordinate, radius: Double, limit: Int) {
            self.center = center
            self.radius = radius
            self.limit = limit
        }

        mutating func add(_ network: RoadNetwork, from source: NetworkDataset) throws {
            for node in network.nodes.values where !node.tags.isEmpty {
                try Task.checkCancellation()
                let distance = GeoMath.distance(center, node.coordinate)
                guard distance <= radius, entries.last.map({ entries.count < limit || distance <= $0.1.distanceMeters }) ?? true,
                      let place = PhotoMapPlaceReference.make(node: node, dataset: source) else { continue }
                insert(place, distance: distance, source: source)
            }
            for area in network.namedPlaceAreas ?? [] {
                try Task.checkCancellation()
                guard let place = PhotoMapPlaceReference.make(area: area, graph: network, dataset: source) else { continue }
                guard let extent = place.areaRadiusMeters,
                      GeoMath.distance(center, place.coordinate) <= radius + extent else { continue }
                let ring = area.nodeIDs.compactMap { network.nodes[$0]?.coordinate }
                guard ring.count == area.nodeIDs.count,
                      let distance = GeoMath.distanceToPlaceFootprint(center, ring: ring) else { continue }
                if distance <= radius { insert(place, distance: distance, source: source) }
            }
        }

        private mutating func insert(_ place: PhotoMapPlaceReference, distance: Double, source: NetworkDataset) {
            let key = Key(objectKey: place.objectKey, name: place.name, category: place.category, coordinate: place.coordinate,
                namespace: source.origin == .openStreetMap ? nil : source.id)
            guard !entries.contains(where: { $0.0 == key }) else { return }
            let index = entries.firstIndex {
                (distance, place.name, place.id) < ($0.1.distanceMeters, $0.1.place.name, $0.1.id)
            } ?? entries.endIndex
            guard index < limit else { return }
            entries.insert((key, .init(place: place, distanceMeters: distance, sourceTitle: source.title)), at: index)
            if entries.count > limit { entries.removeLast() }
        }
    }
}
