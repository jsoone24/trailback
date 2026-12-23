import Foundation

/// The day's photo runs (`JournalPhotoRuns`) with what the blocks' edits read: the day's photos in
/// capture order, the app's groups of them and their times.
public struct RecallDayRuns: Sendable {
    public let day: JournalPhotoDay
    public let runs: [JournalPhotoRuns.Run]
    /// Each photo's place in `day.photoIDs`, worked out once for every run's 사진 옵션.
    public let position: [UUID: Int]
    public init(day: JournalPhotoDay, runs: [JournalPhotoRuns.Run]) {
        self.day = day; self.runs = runs
        position = Dictionary(day.photoIDs.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }
    /// The day's photo runs for its groups (`events`) and the record's blocks (`cells`). `times`: the
    /// capture times of the photos the day keeps (`times(of:)`), empty for a past analysis.
    public static func make(events: [RecallEvent], times: [UUID: Date], cells: [JournalCell]) -> RecallDayRuns {
        let groups = events.compactMap { event -> [UUID]? in
            if case .photos(let photos, _) = event.content { return photos.map(\.id) }
            return nil
        }
        let photoDay = JournalPhotoDay(photoIDs: groups.flatMap { $0 }, groups: groups, times: times)
        // A record saved before a capture time was corrected shows as its next edit will find it: every
        // block of the owner's a run in time again.
        let cells = photoDay.times.isEmpty ? cells
            : (try? JournalNotebook(cells: cells).normalizedRuns(times: photoDay.times))?.cells ?? cells
        return RecallDayRuns(day: photoDay, runs: JournalPhotoRuns.runs(dayPhotoIDs: photoDay.photoIDs, groups: groups, cells: cells))
    }
    /// Capture times of the photos a day keeps (shown in it, or hidden from it): the order its photo
    /// blocks follow. A photo of its record shown on another day has none here, so it never stands
    /// inside one of this day's blocks.
    public static func times(of photos: [TripPhotoMoment]) -> [UUID: Date] {
        Dictionary(photos.compactMap { photo in photo.time.map { (photo.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }
    /// The day's events with its photo groups replaced by its runs: an owner's block takes the group's
    /// place (and name) where its first photo is, and the parts of the group around it stay the app's.
    public static func events(_ events: [RecallEvent], runs: RecallDayRuns) -> [RecallEvent] {
        guard runs.runs.contains(where: { $0.cellID != nil }) else { return events }
        var moments: [UUID: TripPhotoMoment] = [:], episodes: [UUID: RecallPhotoEpisode] = [:]
        for event in events {
            guard case .photos(let photos, let episode) = event.content else { continue }
            for photo in photos { moments[photo.id] = photo; if let episode { episodes[photo.id] = episode } }
        }
        let zones = events.filter(\.isTimeZoneTransition)
        let pieces = runs.runs.compactMap { run -> RecallEvent? in
            let photos = run.photoIDs.compactMap { moments[$0] }
            guard let first = photos.first, let start = first.time, let end = photos.last?.time else { return nil }
            return RecallEvent(sourceID: first.id, start: start, end: end, content: .photos(photos, episodes[first.id]), owner: run.cellID)
        }
        // The runs keep their own order (two can start in the same second); time zone changes go between.
        return interleave(pieces, zones: zones.sorted(by: RecallEvent.inDayOrder), start: \.start)
    }
    /// The row showing each of the itinerary's photos.
    public static func rowOfPhoto(_ rows: [RecallReadingRow]) -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        for (index, row) in rows.enumerated() {
            for event in row.events { if case .photos(let photos, _) = event.content { for photo in photos { result[photo.id] = index } } }
        }
        return result
    }
    /// Whether the line in front of `anchor` (the day's end without one) names its buttons at rest: the
    /// day's opening line, and the lines on either side of the run holding `selected`, the one in front of
    /// the run's first photo and the one after its last (in front of the next run, or at the day's end). The
    /// extra line a day opening with something other than photos has at its very start (`strip`) is not one
    /// of them, nor is a line in front of a photo this day does not hold.
    public func namesButtons(before anchor: UUID?, strip: String?, selected: UUID?) -> Bool {
        let ids = day.photoIDs
        if let anchor, position[anchor] == nil { return false }
        if (anchor.flatMap { position[$0] } ?? ids.count) == 0 { return true }
        guard strip == nil, let selected, let held = runs.firstIndex(where: { $0.photoIDs.contains(selected) }) else { return false }
        if anchor == runs[held].photoIDs.first { return true }
        return held + 1 < runs.count ? anchor == runs[held + 1].photoIDs.first : anchor == nil
    }
    /// Each photo row's run: the run that begins with the row's first photo.
    public static func index(_ rowFirstPhotos: [UUID?], runs: [JournalPhotoRuns.Run]) -> [Int: Int] {
        var runOf: [UUID: Int] = [:]
        for (index, run) in runs.enumerated() { if let first = run.photoIDs.first, runOf[first] == nil { runOf[first] = index } }
        var result: [Int: Int] = [:]
        for (row, first) in rowFirstPhotos.enumerated() { if let first, let run = runOf[first] { result[row] = run } }
        return result
    }
    /// The runs' rows in their own order with the time zone changes (in time order) between them: a
    /// change goes before the first run that starts at or after it.
    public static func interleave<T>(_ pieces: [T], zones: [T], start: (T) -> Date) -> [T] {
        var result: [T] = [], next = 0
        for piece in pieces {
            while next < zones.count, start(zones[next]) <= start(piece) { result.append(zones[next]); next += 1 }
            result.append(piece)
        }
        return result + zones[next...]
    }
}

/// A day's photos as the itinerary shows them, as photo blocks for a day record that has none yet: in
/// time order, a new group after a half-hour pause or a move of a few hundred metres. Each group is one
/// photo block, named by its time.
public enum JournalTimeline {
    /// `zoneDays`: the days the itinerary reads its local clock from, when they are this workspace's.
    public static func cells(photoIDs: [UUID], zoneID: String, workspace: TripWorkspace?, metadata: (UUID) -> PhotoMetadata?,
                             zoneDays: [TripRecallDay]?) -> [JournalCell] {
        let moments = Dictionary(uniqueKeysWithValues: (workspace?.photos ?? []).map { ($0.id, $0) })
        let placements: [UUID: GeoCoordinate] = workspace.map { PhotoFixFusion.placements($0.photos, metadata: metadata) } ?? [:]
        let timed = photoIDs.compactMap { id -> (UUID, Date, GeoCoordinate?)? in
            guard let moment = moments[id], let time = moment.time else { return nil }
            let place: GeoCoordinate? = placements[id] ?? moment.coordinate
            return (id, time, place)
        }.sorted { $0.1 < $1.1 }
        var groups: [[(UUID, Date, GeoCoordinate?)]] = []
        for item in timed {
            if let last = groups.last?.last, item.1.timeIntervalSince(last.1) <= 30 * 60,
               !(last.2.flatMap { a in item.2.map { GeoMath.distance(a, $0) > 400 } } ?? false) {
                groups[groups.count - 1].append(item)
            } else { groups.append([item]) }
        }
        // The same local clock the itinerary shows at that moment (a flight day changes zone), as
        // `recallDisplayZone(at:in:)` reads it.
        let zone = { (date: Date) -> String in
            guard let workspace else { return zoneID }
            let fallback = workspace.revision.trip.timeZoneID
            return zoneDays?.first(where: { $0.contains(date) })?.timeZoneID(at: date, fallback: fallback) ?? fallback
        }
        let format = { (date: Date) in RecallWords.time(date, zoneID: zone(date)) }
        var cells = groups.map { group -> JournalCell in
            let first = group[0].1, last = group[group.count - 1].1
            let title = group.count == 1 || format(first) == format(last) ? format(first) : "\(format(first))–\(format(last))"
            return JournalCell(kind: .photoGroup, title: title, photoIDs: group.map(\.0), coverPhotoID: group[0].0, origin: .sourceDraft)
        }
        let untimed = photoIDs.filter { moments[$0]?.time == nil }
        if !untimed.isEmpty { cells.append(JournalCell(kind: .photoGroup, title: "시각 미확인", photoIDs: untimed, coverPhotoID: untimed[0], origin: .sourceDraft)) }
        return cells
    }
}

extension JournalNotebook {
    /// The blocks a record without any starts with. With `timeline`, the day's photos arrive as one block
    /// per group of the day's story (in time order) instead of one block holding every photo.
    public static func started(narrative: String, photoIDs: [UUID], knowledgeIDs: [UUID], visitIDs: [UUID], routeIDs: [UUID],
                               timeline: [JournalCell]?) throws -> JournalNotebook {
        var cells: [JournalCell] = []
        if !narrative.isEmpty { cells.append(.init(kind: .note, text: narrative)) }
        let grouped = timeline.map { groups in groups.filter { !$0.photoIDs.isEmpty } } ?? []
        if !grouped.isEmpty, Set(grouped.flatMap(\.photoIDs)) == Set(photoIDs) { cells += grouped }
        else if !photoIDs.isEmpty { cells.append(.init(kind: .photoGroup, title: "사진", photoIDs: photoIDs, coverPhotoID: photoIDs.first, origin: .sourceDraft)) }
        if !knowledgeIDs.isEmpty || !visitIDs.isEmpty || !routeIDs.isEmpty {
            cells.append(.init(kind: .event, title: "연결한 여행 자료", knowledgeIDs: knowledgeIDs, visitIDs: visitIDs, routeIDs: routeIDs, origin: .sourceDraft))
        }
        return try JournalNotebook(cells: cells)
    }

    /// The record with every photo block of the owner's a contiguous run of the day's photos in capture
    /// order again, when that still fits its sources; nil when nothing changes. A capture time corrected
    /// since can leave a block's photos apart, and the block comes apart there (its writing stays with its
    /// first part).
    public func runsInOrder(times: [UUID: Date], sources: JournalSources) -> JournalNotebook? {
        guard cells.contains(where: JournalPhotoRuns.isRun), let next = try? normalizedRuns(times: times), next != self,
              (try? next.validate(in: sources)) != nil else { return nil }
        return next
    }
}

/// How a day record written in the itinerary is titled.
public enum JournalItineraryTitle {
    /// The title a record opened in the itinerary takes when it has none: "여행 · 5일차".
    public static func opened(_ title: String, tripTitle: String?, dayNumber: Int) -> String {
        guard title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return title }
        return String(localized: "\(String(describing: tripTitle ?? String(localized: "여행"))) · \(String(describing: dayNumber))일차")
    }
    /// The title a record is saved with: one left empty takes the day's own.
    public static func saved(_ title: String, tripTitle: String?, displayDate: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "\(tripTitle ?? String(localized: "여행")) · \(displayDate)" : title
    }
}

extension JournalSnapshot {
    /// Whether the record's newest revision only follows `baseline` with revisions written outside the
    /// editor (photos taken out of the record or given back to it): writing begun on `baseline` can go on
    /// on it. A record changed by other writing gives false, so that writing is never overwritten.
    public func followsWithoutWriting(journalID: UUID, from baseline: UUID) -> Bool {
        guard let latest = revision(for: journalID) else { return false }
        guard latest.id != baseline else { return true }
        let byID = Dictionary(revisions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var revision: JournalRevision? = latest
        while let current = revision, current.id != baseline {
            guard current.origin != .humanEdit else { return false }
            revision = current.supersedesID.flatMap { byID[$0] }
        }
        return revision != nil
    }
}
