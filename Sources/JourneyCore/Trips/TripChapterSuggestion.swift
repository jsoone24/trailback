import Foundation

/// What one day's located photos say about where the day was spent: a region key for each photo
/// (any stable key the caller derives without regional data, such as the time zone at the photo's
/// position), the area names already known for those photos, and how many located photos the day
/// has in all (a photo may have a region and no name, or neither).
public struct TripChapterDaySample: Equatable, Sendable {
    public let day: Int
    public let regions: [String]
    public let names: [String]
    public let photoCount: Int
    public init(day: Int, regions: [String], names: [String] = [], photoCount: Int? = nil) {
        self.day = day; self.regions = regions; self.names = names
        self.photoCount = max(photoCount ?? 0, regions.count, names.count)
    }
}

/// Proposes chapters for a long trip, deterministically: a new chapter wherever the day's dominant
/// region changes, runs shorter than `minimumDays` joined to a neighbour, and each named after the
/// area name that at least `nameShare` of its located photos carry. Without such a name the chapter
/// stays unnamed and shows its days (`displayTitle`): a region key is never shown as a place name. The same input
/// always gives the same chapters.
public enum TripChapterSuggester {
    public static func suggest(tripID: UUID, samples: [TripChapterDaySample], dayCount: Int, minimumDays: Int = 2,
                               nameShare: Double = 0.3, now: Date = Date()) -> [TripChapter] {
        guard dayCount > 1 else { return [] }
        var regionCounts = [Int: [String: Int]](), nameCounts = [Int: [String: Int]](), photoCounts = [Int: Int]()
        for sample in samples where (1...dayCount).contains(sample.day) {
            photoCounts[sample.day, default: 0] += sample.photoCount
            for region in sample.regions where !region.isEmpty { regionCounts[sample.day, default: [:]][region, default: 0] += 1 }
            for name in sample.names where !name.isEmpty { nameCounts[sample.day, default: [:]][name, default: 0] += 1 }
        }
        // The day's dominant region; a tie keeps the previous day's region, else the smallest key.
        var dominant = [String?](repeating: nil, count: dayCount + 1)
        var previous: String?
        for day in 1...dayCount {
            guard let counts = regionCounts[day], let top = counts.values.max() else { continue }
            let tied = counts.filter { $0.value == top }.map(\.key)
            let chosen = previous.flatMap { tied.contains($0) ? $0 : nil } ?? tied.min()!
            dominant[day] = chosen; previous = chosen
        }
        // Days without located photos belong to the region before them (or after, at the start).
        guard let firstKnown = (1...dayCount).first(where: { dominant[$0] != nil }) else { return [] }
        for day in 1..<firstKnown { dominant[day] = dominant[firstKnown] }
        for day in firstKnown...dayCount where dominant[day] == nil { dominant[day] = dominant[day - 1] }

        struct Run { var region: String; var first: Int; var last: Int; var length: Int { last - first + 1 } }
        var runs: [Run] = []
        for day in 1...dayCount {
            let region = dominant[day]!
            if let last = runs.last, last.region == region { runs[runs.count - 1].last = day }
            else { runs.append(Run(region: region, first: day, last: day)) }
        }
        // Short runs join their longer neighbour (the earlier one on a tie); neighbours of one region then join.
        while runs.count > 1, let index = runs.indices.filter({ runs[$0].length < max(1, minimumDays) })
                .min(by: { (runs[$0].length, $0) < (runs[$1].length, $1) }) {
            let before = index > 0 ? index - 1 : nil, after = index + 1 < runs.count ? index + 1 : nil
            let target: Int
            if let b = before, let a = after { target = runs[a].length > runs[b].length ? a : b }
            else { target = before ?? after! }
            runs[target].first = min(runs[target].first, runs[index].first)
            runs[target].last = max(runs[target].last, runs[index].last)
            runs.remove(at: index)
            var joined: [Run] = []
            for run in runs {
                if let last = joined.last, last.region == run.region { joined[joined.count - 1].last = run.last }
                else { joined.append(run) }
            }
            runs = joined
        }
        // One region for the whole trip: nothing to divide.
        guard runs.count > 1 else { return [] }
        return runs.enumerated().map { offset, run in
            var names = [String: Int](), located = 0
            for day in run.first...run.last {
                located += photoCounts[day] ?? 0
                for (name, count) in nameCounts[day] ?? [:] { names[name, default: 0] += count }
            }
            let top = names.max { ($0.value, $1.key) < ($1.value, $0.key) }
            let title = top.flatMap { located > 0 && Double($0.value) >= nameShare * Double(located) ? $0.key : nil }
                ?? ""
            return TripChapter(tripID: tripID, title: title, firstDay: run.first, lastDay: run.last,
                               colorIndex: offset % TripChapter.paletteCount, origin: .suggested, updatedAt: now)
        }
    }
}
