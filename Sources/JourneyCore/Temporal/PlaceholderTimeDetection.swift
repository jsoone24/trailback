import Foundation

/// Finds capture times a tool wrote, not a camera.
///
/// A photo passed on through a messenger loses its capture time. When such photos are later saved or
/// exported in one go, the tool stamps them one after another: each recorded time is exactly one
/// second after the one before, all on the day they were saved, whenever they were really taken. No
/// file name or app is looked at; only the times, the cameras and the GPS clock of the photos given.
///
/// A run is five or more photos of one source whose recorded times step by exactly one second, one
/// photo per second. Three things keep a real sequence (a burst, an interval shot) out of it:
/// - a photo whose recorded time agrees with its own GPS clock (UTC, a whole quarter hour apart) was
///   taken then, and is never part of a run;
/// - five or more photos in a row whose GPS clocks step with their recorded times were taken one
///   second apart, however far the camera's clock is off: a stamp keeps the GPS clocks of the
///   moments the photos were really taken, which do not follow the stamp;
/// - a run needs five photos that no camera of the set vouches for: photos without a camera, or from
///   a camera that took fewer photos outside such runs than inside them.
/// Every photo of a run that qualifies is flagged, also one from a known camera standing in it: the
/// tool stamped it with the others.
public enum PlaceholderTimeDetector {
    public static let minimumRun = 5

    /// Photos stamped together, in the order of their recorded times (the order the tool wrote them).
    public struct Run: Equatable, Sendable {
        public let sourceID: UUID
        public let photoIDs: [UUID]
    }

    /// Whether the recorded time agrees with the photo's GPS clock: the difference is a time-zone
    /// offset (a quarter hour, at most 14 hours) to within two minutes.
    public static func gpsClockAgrees(_ metadata: PhotoMetadata) -> Bool {
        guard let wall = CameraClock.dialKey(metadata.capturedAt), let text = metadata.gpsTimestamp, !text.isEmpty,
              let utc = CameraClock.dialKey(text) else { return false }
        let difference = wall - utc
        let quarter = (difference / 900).rounded() * 900
        return abs(difference - quarter) <= 120 && abs(quarter) <= 14 * 3600
    }

    /// How far the recorded time is ahead of the photo's GPS clock, in seconds; nil without both.
    static func gpsClockLead(_ metadata: PhotoMetadata) -> TimeInterval? {
        guard let wall = CameraClock.dialKey(metadata.capturedAt), let text = metadata.gpsTimestamp, !text.isEmpty,
              let utc = CameraClock.dialKey(text) else { return nil }
        return wall - utc
    }

    /// The stretches of a chain left when every sequence the GPS clock followed is taken out: five or
    /// more photos in a row whose lead over the GPS clock stays within two seconds.
    static func withoutClockedSequences(_ chain: [PhotoRecord]) -> [[PhotoRecord]] {
        var pieces: [[PhotoRecord]] = [], piece: [PhotoRecord] = [], index = 0
        while index < chain.count {
            var end = index, low = Double.infinity, high = -Double.infinity
            while end < chain.count, let lead = gpsClockLead(chain[end].metadata), max(high, lead) - min(low, lead) <= 2 {
                low = min(low, lead); high = max(high, lead); end += 1
            }
            if end - index >= minimumRun {
                pieces.append(piece); piece = []; index = end
            } else { piece.append(chain[index]); index += 1 }
        }
        pieces.append(piece)
        return pieces.filter { $0.count >= minimumRun }
    }

    public static func runs(in photos: [PhotoRecord]) -> [Run] {
        // Chains of consecutive seconds holding one photo each, per source.
        var chains: [(source: UUID, photos: [PhotoRecord])] = []
        // Each photo's recorded second (nil when its GPS clock agrees, or it has no readable time) stands
        // alone: worked out in runs of photos side by side, joined in order.
        let run = max(256, photos.count / (RoutingTuning.workers * 4) + 1)
        let seconds: [Int?] = ParallelWork.mapInOrder(Array(stride(from: 0, to: photos.count, by: run))) { first -> [Int?] in
            photos[first..<min(first + run, photos.count)].map { photo -> Int? in
                guard !gpsClockAgrees(photo.metadata), let wall = CameraClock.dialKey(photo.metadata.capturedAt) else { return nil }
                return Int(wall)
            }
        }.flatMap { $0 }
        let sources = Dictionary(grouping: photos.indices, by: { photos[$0].sourceID })
        for source in sources.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            var bySecond: [Int: [PhotoRecord]] = [:]
            for index in sources[source] ?? [] {
                guard let second = seconds[index] else { continue }
                bySecond[second, default: []].append(photos[index])
            }
            var chain: [PhotoRecord] = [], last: Int?
            func close() { for piece in withoutClockedSequences(chain) { chains.append((source, piece)) }; chain = [] }
            for second in bySecond.keys.sorted() {
                guard let only = bySecond[second], only.count == 1 else { close(); last = nil; continue }
                if let last, second != last + 1 { close() }
                chain.append(only[0]); last = second
            }
            close()
        }
        guard !chains.isEmpty else { return [] }
        // A camera vouches for its photos when it took at least five outside every chain, and no fewer than inside.
        func camera(_ photo: PhotoRecord) -> String { (photo.metadata.camera ?? "").trimmingCharacters(in: .whitespaces) }
        let chained = Set(chains.flatMap { $0.photos.map(\.id) })
        var inside: [String: Int] = [:], outside: [String: Int] = [:]
        for photo in photos {
            let name = camera(photo)
            guard !name.isEmpty else { continue }
            if chained.contains(photo.id) { inside[name, default: 0] += 1 } else { outside[name, default: 0] += 1 }
        }
        func vouched(_ photo: PhotoRecord) -> Bool {
            let name = camera(photo)
            guard !name.isEmpty, let others = outside[name] else { return false }
            return others >= 5 && others >= (inside[name] ?? 0)
        }
        return chains.compactMap { chain in
            chain.photos.filter { !vouched($0) }.count >= minimumRun ? Run(sourceID: chain.source, photoIDs: chain.photos.map(\.id)) : nil
        }
    }

    /// Every photo whose recorded time is a placeholder.
    public static func photoIDs(in photos: [PhotoRecord]) -> Set<UUID> { Set(runs(in: photos).flatMap(\.photoIDs)) }
}
