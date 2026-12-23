import Foundation

extension BlockPlace {
    /// Where the map and the route stand each photo now, with the reading the map's stay of a block is
    /// worked out from (`ArchiveStore.blockPlacePhotos`). A place, a name or a trusted position the owner gave
    /// makes the photo the owner's to move. A photo set aside as unreachable stands nowhere.
    /// `estimates` and `impossible` are the trip's photo placements (`TripPhotoPlacements`).
    public static func photos(_ ids: [UUID], workspace: TripWorkspace, choices: [UUID: PhotoPlacementChoice.Choice],
                              temporal: TemporalSnapshot?, estimates: [UUID: GeoCoordinate], impossible: Set<UUID>) -> [Photo] {
        let wanted = Set(ids)
        var moments: [UUID: TripPhotoMoment] = [:], readings: [UUID: TrackObservation] = [:]
        for moment in workspace.photos where wanted.contains(moment.id) { moments[moment.id] = moment }
        // As the map reads them (`recallPhotoStays`): a photo's first reading of the trip's.
        for observation in workspace.observations where observation.origin != .timelineDerived && !observation.coordinate.isNullIsland {
            if let photo = observation.recallPhotoID, wanted.contains(photo), readings[photo] == nil { readings[photo] = observation }
        }
        return ids.compactMap { id in
            guard let moment = moments[id] else { return nil }
            let reading = readings[id]
            let choice = choices[id]
            let owner = moment.locationBasis == .humanAnchor || moment.locationBasis == .reviewedEstimate
                || choice == .recorded || choice == .confirmed
                || reading?.origin == .humanPhotoPlace || reading?.origin == .reviewedPhotoLocation
            let named = temporal?.locationRevision(for: id)?.placeAssociationOnly == true
            // Before the trip's route is first worked out there are no readings: a photo's own GPS stands in.
            let embedded = workspace.observations.isEmpty && moment.locationBasis == .embedded ? moment.coordinate : nil
            let sample = reading.map {
                RecallPhotoStays.Sample(id: $0.id, time: $0.timestamp, coordinate: $0.coordinate, accuracyMeters: $0.accuracyMeters, reader: $0.segmentID)
            } ?? embedded.map { RecallPhotoStays.Sample(id: id, time: moment.time ?? .distantPast, coordinate: $0, accuracyMeters: nil, reader: "") }
            let kind: Photo.Kind = owner ? .owner : named ? .named : reading?.origin == .photoGPS || embedded != nil ? .gps : .estimate
            let shown = reading?.coordinate ?? (impossible.contains(id) ? nil : estimates[id] ?? moment.coordinate)
            return .init(id: id, time: moment.time, coordinate: shown, kind: kind, reading: sample)
        }
    }

    /// The owner placements that stand photos at the block's place (`ArchiveStore.blockPlaces`). A name the owner
    /// gave a photo stays with it at its new place; the map place it named, at another position, does not.
    /// `current`: the place setting each photo has now; `digest`: the photo's content digest.
    public static func settings(_ targets: [(UUID, GeoCoordinate)], current: (UUID) -> PhotoPlaceSetting?,
                                digest: (UUID) -> String?) -> [UUID: PhotoPlaceSetting] {
        var places: [UUID: PhotoPlaceSetting] = [:]
        for (id, coordinate) in targets {
            let name = current(id)?.anchor?.placeName ?? ""
            guard let anchor = try? ManualPhotoAnchor(placeName: name, coordinate: coordinate, radiusMeters: nil,
                reason: LibrarySession.BlockPlacement.reason, originalSHA256: digest(id)) else { continue }
            places[id] = PhotoPlaceSetting(anchor: anchor)
        }
        return places
    }
}
