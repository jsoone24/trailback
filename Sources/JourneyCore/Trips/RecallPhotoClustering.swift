import Foundation

/// Display-only geographic buckets. Representatives retain an actual photo coordinate, never a fabricated place.
public enum RecallPhotoClustering {
    /// Fewer photos than this are counted into cells on the calling thread alone.
    static let minimumParallelPhotos = 8192

    public static func groups(_ photos: [TripPhotoMoment], center: GeoCoordinate, latitudeSpan: Double, longitudeSpan: Double,
                              width: Double, height: Double, maximumClusters: Int = 120, idPrefix: String = "") throws -> [RecallPhotoCluster] {
        try grid(photos, center: center, latitudeSpan: latitudeSpan, longitudeSpan: longitudeSpan, width: width, height: height,
            maximumClusters: maximumClusters, idPrefix: idPrefix).groups
    }

    /// The groups and the grid cell (degrees) they were made with. The cell starts from the zoom and
    /// doubles until no more than `maximumClusters` groups remain.
    ///
    /// `counting` is the part of the region that is on screen: the cell is sized for the groups inside
    /// it, while every photo of the wider region is grouped, so the groups beside the screen are the
    /// same ones before and after a pan. `previousCell` is the cell now in use: it stays while the
    /// screen holds at most half again `maximumClusters` groups and a finer cell would hold too many,
    /// so a pan between a sparse and a dense area does not rename every group and make MapKit take
    /// each pin away and add it again.
    public static func grid(_ photos: [TripPhotoMoment], center: GeoCoordinate, latitudeSpan: Double, longitudeSpan: Double,
                            width: Double, height: Double, maximumClusters: Int = 120, idPrefix: String = "",
                            counting: RecallMapWindow? = nil, previousCell: Double? = nil,
                            workers: Int = RoutingTuning.workers) throws -> (cell: Double, groups: [RecallPhotoCluster]) {
        guard photos.count <= 100_000, latitudeSpan.isFinite, longitudeSpan.isFinite,
              latitudeSpan > 0, latitudeSpan <= 180, longitudeSpan > 0, longitudeSpan <= 360,
              width.isFinite, height.isFinite, width > 0, height > 0, (1...500).contains(maximumClusters) else {
            throw LibraryError.temporal(String(localized: "사진 지도 표시 범위를 확인할 수 없습니다."))
        }
        let visible = try photos.filter { photo in
            guard let coordinate = photo.coordinate, photo.time?.timeIntervalSince1970.isFinite == true else { return false }
            _ = try GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude)
            let delta = abs(coordinate.longitude - center.longitude).truncatingRemainder(dividingBy: 360)
            return abs(coordinate.latitude - center.latitude) <= latitudeSpan * 0.65 && min(delta, 360 - delta) <= longitudeSpan * 0.65
        }
        struct Bucket: Hashable { let latitude: Int, longitude: Int }
        func bucket(_ photo: TripPhotoMoment, _ cell: Double) -> Bucket {
            let coordinate = photo.coordinate!
            let longitude = coordinate.longitude == 180 ? -180 : coordinate.longitude
            return Bucket(latitude: Int(floor((coordinate.latitude + 90) / cell)), longitude: Int(floor((longitude + 180) / cell)))
        }
        let counted = counting.map { window in visible.filter { window.contains($0.coordinate!) } } ?? visible
        // A cell's groups are counted in runs side by side, each run's cells gathered on its own and then
        // put together: the same cells, so the same count. Fewer photos are counted here alone.
        let workers = counted.count < Self.minimumParallelPhotos ? 1 : max(1, workers)
        let part = max(Self.minimumParallelPhotos / 4, counted.count / (workers * 4) + 1)
        let starts = Array(stride(from: 0, to: counted.count, by: part))
        func count(_ cell: Double) throws -> Int {
            try Task.checkCancellation()
            guard workers > 1 else { return Set(counted.map { bucket($0, cell) }).count }
            let runs = ParallelWork.mapInOrder(starts, width: workers) { start in
                Set(counted[start..<min(start + part, counted.count)].map { bucket($0, cell) })
            }
            return runs.dropFirst().reduce(into: runs.first ?? []) { $0.formUnion($1) }.count
        }
        let base = pow(2, floor(log2(max(0.000001, max(latitudeSpan * 90 / height, longitudeSpan * 110 / width)))))
        var cell = base
        if let previousCell, previousCell >= base, previousCell <= 1024, try count(previousCell) <= maximumClusters * 3 / 2,
           try previousCell == base || count(previousCell / 2) > maximumClusters {
            cell = previousCell
        } else {
            while cell < 1024, try count(cell) > maximumClusters { cell *= 2 }
        }
        try Task.checkCancellation()
        let groups = Dictionary(grouping: visible) { bucket($0, cell) }.map { key, values in
            let sorted = values.sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture) }
            return RecallPhotoCluster(id: "\(idPrefix)\(cell):\(key.latitude):\(key.longitude)", coordinate: sorted[0].coordinate!, photos: sorted)
        }.sorted { $0.id < $1.id }
        return (cell, groups)
    }

    /// The trip days a group's photos were taken on: "3일차", "3-5일차", "1·4일차", or for a group
    /// spread over many separate days "1-9일차 중 5일". Nil when no photo falls on a trip day.
    /// Linear in the photos when they are in time order, as a cluster's are.
    public static func dayLabel(_ photos: [TripPhotoMoment], days: [TripRecallDay]) -> String? {
        let ordered = days.sorted { $0.interval.start < $1.interval.start }
        var numbers = Set<Int>()
        var index = 0
        var previous: Date?
        for time in photos.lazy.compactMap(\.time) {
            if let previous, time < previous { index = 0 }
            previous = time
            while index < ordered.count, ordered[index].interval.end <= time { index += 1 }
            if index < ordered.count, ordered[index].contains(time) { numbers.insert(ordered[index].number) }
        }
        let sorted = numbers.sorted()
        guard let first = sorted.first, let last = sorted.last else { return nil }
        var runs: [ClosedRange<Int>] = []
        for number in sorted {
            if let run = runs.last, run.upperBound + 1 == number { runs[runs.count - 1] = run.lowerBound...number }
            else { runs.append(number...number) }
        }
        guard runs.count <= 3 else { return String(localized: "\(String(describing: first))-\(String(describing: last))일차 중 \(String(describing: sorted.count))일") }
        let joined = runs.map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound)-\($0.upperBound)" }.joined(separator: "·")
        return String(localized: "\(String(describing: joined))일차")
    }
}
