import Foundation

/// Several visits at one named point share a marker, but keep their own photos
/// and evidence. Equal names alone do not identify the same place.
public struct RecallMapPlacePin: Identifiable, Sendable {
    public struct ID: Hashable, Sendable {
        let title: String
        let latitude: Double
        let longitude: Double
    }

    public let id: ID
    public let title: String
    public let coordinate: GeoCoordinate
    public let visits: [RecallMapPlaceGroup]

    public var photoCount: Int {
        visits.reduce(0) { $0 + $1.photoGroup.photos.count }
    }

    public static func groupVisits(_ visits: [RecallMapPlaceGroup]) -> [Self] {
        let ordered = visits.sorted {
            let lhs = $0.photoGroup.photos.first?.time ?? .distantFuture
            let rhs = $1.photoGroup.photos.first?.time ?? .distantFuture
            return lhs == rhs ? $0.id.uuidString < $1.id.uuidString : lhs < rhs
        }
        var keys: [ID] = []
        var groups: [ID: [RecallMapPlaceGroup]] = [:]
        for visit in ordered {
            let point = visit.photoGroup.coordinate
            let key = ID(title: visit.title, latitude: point.latitude,
                         longitude: point.longitude == 180 ? -180 : point.longitude)
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(visit)
        }
        return keys.compactMap { key in
            guard let visits = groups[key], let first = visits.first else { return nil }
            return Self(id: key, title: key.title, coordinate: first.photoGroup.coordinate, visits: visits)
        }
    }
}
