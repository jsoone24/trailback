import Foundation

extension RecallPhotoClustering {
    /// One of a day's itinerary bundles, as the map groups it.
    public struct Bundle: Equatable, Hashable, Sendable {
        /// Stable across pans and zooms: the owner's block id, or the app group's first photo.
        public let id: String
        public let photoIDs: [UUID]
        /// The owner's choice for the bundle (한 곳으로 모으기 / 나눠 보기); nil leaves it to `RecallPhotoBundleShape`.
        public let shape: RecallPhotoBundleShape.Shape?
        public init(id: String, photoIDs: [UUID], shape: RecallPhotoBundleShape.Shape? = nil) {
            self.id = id; self.photoIDs = photoIDs; self.shape = shape
        }
    }

    /// The map groups of `bundles`, laid out like the itinerary: a collapsed bundle is one group at its
    /// middle photo, a spread one a group per part of its walk (`RecallPhotoBundleShape`). Groups whose
    /// icons would stand closer than `mergePoints` on screen are one, at the larger group's icon, so a
    /// zoomed-out day shows one icon per place. Nothing depends on the camera's position, only on its
    /// zoom, so a pan keeps every group and its id.
    ///
    /// - Parameters:
    ///   - photos: the photos as the map draws them (their displayed positions); photos without a
    ///     position, or in no bundle, are left out and listed by neither result set.
    ///   - recorded: where each photo was recorded, which decides a bundle's shape; the displayed
    ///     position when missing.
    ///   - accuracy: each photo's stated horizontal error in metres.
    /// - Returns: the groups, sorted by id; the photos of collapsed bundles (no turn splits them);
    ///   and every photo placed in a group.
    public static func bundleGroups(_ bundles: [Bundle], photos: [TripPhotoMoment], recorded: [UUID: GeoCoordinate] = [:],
                                    accuracy: [UUID: Double] = [:], metresPerPoint: Double, mergePoints: Double = 36,
                                    width: Int = RoutingTuning.workers) throws
        -> (groups: [RecallPhotoCluster], collapsed: Set<UUID>, placed: Set<UUID>) {
        guard metresPerPoint.isFinite, metresPerPoint > 0 else { return ([], [], []) }
        var shown: [UUID: TripPhotoMoment] = [:]
        for photo in photos where photo.coordinate != nil && shown[photo.id] == nil { shown[photo.id] = photo }
        struct Unit { let id: String; var photos: [TripPhotoMoment]; let anchor: GeoCoordinate }
        var units: [Unit] = [], collapsed = Set<UUID>(), placed = Set<UUID>()
        // Which photos each bundle holds depends on the bundles before it (a photo is in the first only),
        // so they are gone through in order; each bundle's shape and parts are then its own photos' alone,
        // worked out side by side in runs of bundles and taken in bundle order. One run of 32 bundles or
        // fewer is worked out on the calling thread.
        var held: [(bundle: Bundle, members: [TripPhotoMoment])] = []
        for bundle in bundles {
            try Task.checkCancellation()
            let members = bundle.photoIDs.compactMap { shown[$0] }.filter { !placed.contains($0.id) }
            guard !members.isEmpty else { continue }
            placed.formUnion(members.map(\.id))
            held.append((bundle, members))
        }
        func shaped(_ bundle: Bundle, _ members: [TripPhotoMoment]) -> (collapsed: Bool, units: [Unit]) {
            var units: [Unit] = []
            let byID = Dictionary(members.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let evidence = members.map { photo in
                RecallPhotoBundleShape.Point(id: photo.id, time: photo.time, coordinate: recorded[photo.id] ?? photo.coordinate!,
                    accuracyMeters: accuracy[photo.id])
            }
            let shape = bundle.shape ?? RecallPhotoBundleShape.shape(evidence)
            for part in RecallPhotoBundleShape.parts(evidence, shape: shape) {
                let partPhotos = part.compactMap { byID[$0.id] }
                // The icon stands at the part's middle photo where the map draws it.
                let drawn = partPhotos.map { RecallPhotoBundleShape.Point(id: $0.id, time: $0.time, coordinate: $0.coordinate!) }
                guard let middle = RecallPhotoBundleShape.centre(drawn), let first = partPhotos.first else { continue }
                let id = shape == .collapsed ? bundle.id : "\(bundle.id):\(first.id.uuidString)"
                units.append(Unit(id: id, photos: partPhotos, anchor: middle.coordinate))
            }
            return (shape == .collapsed, units)
        }
        let part = max(32, held.count / (max(1, width) * 4) + 1)
        let found = try ParallelWork.orderedMap(Array(stride(from: 0, to: held.count, by: part)), width: width) { first in
            held[first..<min(first + part, held.count)].map { shaped($0.bundle, $0.members) }
        }.flatMap { $0 }
        for ((_, members), made) in zip(held, found) {
            if made.collapsed { collapsed.formUnion(members.map(\.id)) }
            units += made.units
        }
        // Larger groups keep their icon; a smaller one within reach joins the nearest of them.
        units.sort { $0.photos.count == $1.photos.count ? $0.id < $1.id : $0.photos.count > $1.photos.count }
        let reach = max(1, mergePoints) * metresPerPoint
        let cell = reach / 111_320
        struct Key: Hashable { let row: Int, column: Int }
        func key(_ coordinate: GeoCoordinate) -> Key {
            let scale = max(0.01, cos(min(89, abs(coordinate.latitude)) * .pi / 180))
            return Key(row: Int(floor(coordinate.latitude / cell)), column: Int(floor(coordinate.longitude * scale / cell)))
        }
        var kept: [Unit] = [], index: [Key: [Int]] = [:]
        for unit in units {
            try Task.checkCancellation()
            let middle = key(unit.anchor)
            var nearest: (index: Int, metres: Double)?
            for row in (middle.row - 1)...(middle.row + 1) {
                for column in (middle.column - 1)...(middle.column + 1) {
                    for candidate in index[Key(row: row, column: column)] ?? [] {
                        let metres = GeoMath.distance(kept[candidate].anchor, unit.anchor)
                        if metres < reach, metres < (nearest?.metres ?? .infinity) { nearest = (candidate, metres) }
                    }
                }
            }
            if let nearest {
                kept[nearest.index].photos += unit.photos
            } else {
                index[middle, default: []].append(kept.count)
                kept.append(unit)
            }
        }
        let groups = kept.map { unit in
            RecallPhotoCluster(id: unit.id, coordinate: unit.anchor, photos: unit.photos.sorted {
                $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture)
            })
        }.sorted { $0.id < $1.id }
        return (groups, collapsed, placed)
    }
}
