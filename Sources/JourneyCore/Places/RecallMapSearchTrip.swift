import Foundation

/// What a place search knows of the open trip: its own places, and where its photos stand.
public struct RecallMapSearchTrip: Sendable {
    public struct Photo: Sendable {
        public let id: UUID; public let coordinate: GeoCoordinate; public let time: Date?
        public init(id: UUID, coordinate: GeoCoordinate, time: Date?) { self.id = id; self.coordinate = coordinate; self.time = time }
    }
    public let key: String
    public let places: [PlaceSearchCandidate]
    public let photos: [Photo]
    /// At most a few hundred of the photo spots, for "near the trip".
    public let samplePoints: [GeoCoordinate]

    public static let empty = RecallMapSearchTrip(key: "", places: [], photos: [], samplePoints: [])

    /// The trip's landmark visits, the places its photos are connected to (`pins`: the map's place pins,
    /// each with its photos), and the names its photo spots were given (one place per name within about
    /// a kilometre). `photos`: where each photo is shown.
    public static func make(key: String, photos: [Photo], visits: RecallLandmarkVisitSet?,
                            pins: [(title: String, coordinate: GeoCoordinate, photoIDs: [UUID])],
                            areaNames: [String: OfflinePlaceNameSet.Entry]) -> RecallMapSearchTrip {
        var places: [PlaceSearchCandidate] = []
        if let visits {
            for visit in visits.visits {
                guard let coordinate = visit.coordinate else { continue }
                let names = [visit.names.ko, visit.names.en, visit.names.name].compactMap { $0 }
                places.append(PlaceSearchCandidate(id: "visit:\(visit.id)", names: names.isEmpty ? [visit.shownTitle] : names, title: visit.shownTitle,
                    kind: .visit, placeClass: visit.placeClass, coordinate: coordinate, importance: 60, photoIDs: visit.memberPhotoIDs,
                    placeNames: visit.names))
            }
        }
        for pin in pins {
            places.append(PlaceSearchCandidate(id: "pin:\(pin.title):\(pin.coordinate.latitude),\(pin.coordinate.longitude)", names: [pin.title],
                title: pin.title, kind: .tripPlace, coordinate: pin.coordinate, importance: 50, photoIDs: pin.photoIDs))
        }
        // Named spots: the photos of one name within about a kilometre are one place.
        var spots: [String: [Photo]] = [:]
        var names: [String: String] = [:]
        for photo in photos {
            guard let name = OfflinePlaceNameSet.areaName(areaNames[OfflinePlaceNameSet.key(photo.coordinate)]), !name.isEmpty else { continue }
            let key = "\(name)|\(Int((photo.coordinate.latitude * 100).rounded())):\(Int((photo.coordinate.longitude * 100).rounded()))"
            spots[key, default: []].append(photo); names[key] = name
        }
        for (key, members) in spots.sorted(by: { $0.key < $1.key }) {
            guard let name = names[key] else { continue }
            let latitudes = members.map(\.coordinate.latitude), longitudes = members.map(\.coordinate.longitude)
            guard let centre = try? GeoCoordinate(latitude: latitudes.reduce(0, +) / Double(members.count),
                                                  longitude: longitudes.reduce(0, +) / Double(members.count)) else { continue }
            let bounds = PlaceSearchBounds(south: latitudes.min()!, west: longitudes.min()!, north: latitudes.max()!, east: longitudes.max()!)
            // The store's names of the spot go with it; they give no original beside a name Apple gave.
            places.append(PlaceSearchCandidate(id: "spot:\(key)", names: [name], title: name, kind: .photoSpot, coordinate: centre,
                bounds: bounds.radiusMetres > 30 ? bounds : nil, importance: 40, photoIDs: members.map(\.id),
                placeNames: areaNames[OfflinePlaceNameSet.key(members[0].coordinate)]?.names))
        }
        let stride = max(1, photos.count / 300)
        let sample = Swift.stride(from: 0, to: photos.count, by: stride).map { photos[$0].coordinate }
        return RecallMapSearchTrip(key: key, places: places, photos: photos, samplePoints: sample)
    }

    /// The trip's photos taken in or near the place, and those it stands for, in time order.
    public func nearbyPhotos(_ place: PlaceSearchCandidate) -> [UUID] {
        let own = Set(place.photoIDs)
        return photos.filter { own.contains($0.id) || place.isNear($0.coordinate) }
            .sorted { ($0.time ?? .distantFuture, $0.id.uuidString) < ($1.time ?? .distantFuture, $1.id.uuidString) }
            .map(\.id)
    }
}
