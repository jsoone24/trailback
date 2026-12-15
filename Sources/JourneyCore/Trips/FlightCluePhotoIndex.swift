import Foundation

/// Read-only discovery across trip members. A time distance orders photos; it does not locate them.
public struct FlightCluePhotoIndex: Sendable {
    private struct Entry: Sendable {
        let photo: PhotoRecord
        let fields: [String]
        let order: String
        let distance: TimeInterval?
        let lacksGPS: Bool
    }
    private let all: [Entry]
    private let unlocated: [Entry]

    public init(photos: [PhotoRecord], members: Set<UUID>, changed: Set<UUID>, moments: [TripPhotoMoment],
                nearby: Set<UUID>, dates: PhotoCaptureDisplayIndex, content: PhotoContentIndex) {
        let times = Dictionary(moments.compactMap { m in m.time.map { (m.photoID, $0) } }, uniquingKeysWith: { a, _ in a })
        let anchors = nearby.intersection(members).subtracting(changed).compactMap { times[$0] }.sorted()
        func nearest(_ time: Date) -> TimeInterval? {
            guard !anchors.isEmpty else { return nil }
            var low = 0, high = anchors.count
            while low < high {
                let mid = low + (high - low) / 2
                if anchors[mid] < time { low = mid + 1 } else { high = mid }
            }
            let before = low > 0 ? time.timeIntervalSince(anchors[low - 1]) : .infinity
            let after = low < anchors.count ? anchors[low].timeIntervalSince(time) : .infinity
            return min(before, after)
        }
        all = photos.filter { members.contains($0.id) && !changed.contains($0.id) }.map { photo in
            let date = dates.value(for: photo.id)
            let meta = photo.metadata
            let hasGPS = meta.latitude.flatMap { lat in meta.longitude.flatMap { try? GeoCoordinate(latitude: lat, longitude: $0) } } != nil
            return Entry(photo: photo, fields: [photo.filename, meta.camera, date?.dayKey,
                date?.localTimestamp, meta.capturedAt, content.document(for: photo.id)?.text].compactMap { $0 },
                order: date?.sortKey ?? "9999", distance: times[photo.id].flatMap(nearest), lacksGPS: !hasGPS)
        }.sorted { ($0.order, $0.photo.id.uuidString) < ($1.order, $1.photo.id.uuidString) }
        unlocated = all.filter(\.lacksGPS).sorted {
            ($0.distance ?? .infinity, $0.order, $0.photo.id.uuidString) <
            ($1.distance ?? .infinity, $1.order, $1.photo.id.uuidString)
        }
    }

    public func photos(withoutGPS: Bool, query: String) -> [PhotoRecord] {
        let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return (withoutGPS ? unlocated : all).compactMap { entry in
            tokens.allSatisfy { token in entry.fields.contains { $0.localizedStandardContains(token) } } ? entry.photo : nil
        }
    }
}
