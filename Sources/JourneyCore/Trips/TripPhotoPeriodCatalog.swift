import Foundation

/// The library read once for a trip editor, so moving a date only compares times. Read-only: it never
/// changes a trip, and a photo's time is its camera clock with the saved corrections, as everywhere else.
public struct TripPhotoPeriodCatalog: Sendable {
    /// Each photo's own corrected time, when it is known.
    public let times: [UUID: Date]
    /// Photos another trip holds.
    public let elsewhere: Set<UUID>
    /// Photos the owner took out of this trip while their time lay inside the period it had then. A photo
    /// that left because the dates moved is not one of them.
    public let takenOut: Set<UUID>
    /// Photos of the trip whose time is an estimate, a received photo's or a placeholder: dates never take them out.
    public let keptMembers: Set<UUID>
    /// Each location record's first and last reading.
    public let sourceSpans: [UUID: ClosedRange<Date>]

    public init(times: [UUID: Date], elsewhere: Set<UUID>, takenOut: Set<UUID>, keptMembers: Set<UUID>, sourceSpans: [UUID: ClosedRange<Date>]) {
        self.times = times; self.elsewhere = elsewhere; self.takenOut = takenOut
        self.keptMembers = keptMembers; self.sourceSpans = sourceSpans
    }

    /// `tripID` is the trip being edited (nil for a new one) and `members` the photos it holds as saved.
    public static func make(photos: [PhotoRecord], temporal: TemporalSnapshot, trips: TripSnapshot, tripID: UUID?,
                            members: Set<UUID>, zones: [TimeZone]) -> Self {
        // Each photo's time and whether it stays stand alone: worked out in runs of photos, all runs at once.
        let run = max(256, photos.count / (RoutingTuning.workers * 4) + 1)
        let found = ParallelWork.mapInOrder(Array(stride(from: 0, to: photos.count, by: run))) { first -> [(id: UUID, time: Date?, kept: Bool)] in
            photos[first..<min(first + run, photos.count)].map { photo in
                let clock = temporal.clockRevision(for: photo.id)
                var time: Date?
                if let resolution = try? CameraClock.resolve(photo.metadata, parameters: clock?.parameters),
                   let corrected = resolution.corrected, corrected.timeIntervalSince1970.isFinite { time = corrected }
                guard members.contains(photo.id) else { return (photo.id, time, false) }
                let estimated = clock?.parameters?.isEstimate == true
                    || clock?.reason.hasPrefix(LibrarySession.sharedPhotoTimeReason) == true
                    || clock?.reason.hasPrefix(LibrarySession.placeholderTimeReason) == true
                let received = SharedPhotoDetector.detect(filename: photo.filename, metadata: photo.metadata,
                    fileModified: photo.fingerprint.modified, zones: zones) != nil
                return (photo.id, time, estimated || received)
            }
        }
        var times: [UUID: Date] = [:], kept: Set<UUID> = []
        times.reserveCapacity(photos.count)
        for item in found.joined() {
            if let time = item.time { times[item.id] = time }
            if item.kept { kept.insert(item.id) }
        }
        let elsewhere = Set(trips.trips.filter { $0.trip.id != tripID }.flatMap(\.trip.photoIDs))
        return Self(times: times, elsewhere: elsewhere,
            takenOut: tripID.map { takenOut(of: $0, revisions: trips.revisions, times: times).subtracting(members) } ?? [],
            keptMembers: kept, sourceSpans: sourceSpans(temporal.points))
    }

    /// Walks the trip's saved versions in order: a photo that left while its time was inside the period
    /// of the version without it was taken out by the owner; one that left with the dates was not.
    /// A photo that came back later counts from its last departure. A version that only takes back the
    /// one before it (its photos are those of the version before that, as ⌘Z saves them) leaves each
    /// photo as it stood then: a library photo put in and taken back is a library photo again.
    static func takenOut(of tripID: UUID, revisions: [TripRevision], times: [UUID: Date]) -> Set<UUID> {
        let history = revisions.filter { $0.trip.id == tripID }
        var departed: [UUID: Bool] = [:], standing: [[UUID: Bool]] = [[:]]
        for index in history.indices.dropFirst() {
            let previous = history[index - 1], next = history[index]
            let before = Set(previous.trip.photoIDs), after = Set(next.trip.photoIDs)
            if index >= 2, before != after, after == Set(history[index - 2].trip.photoIDs) {
                departed = standing[index - 2]
            } else {
                for id in after.subtracting(before) { departed[id] = nil }
                for id in before.subtracting(after) {
                    // A photo with no known time cannot have left because of the dates.
                    departed[id] = times[id].map { $0 >= next.trip.start && $0 <= next.trip.end } ?? true
                }
            }
            standing.append(departed)
        }
        return Set(departed.filter(\.value).keys)
    }

    static func sourceSpans(_ points: [TrackObservation]) -> [UUID: ClosedRange<Date>] {
        var spans: [UUID: ClosedRange<Date>] = [:]
        for point in points {
            let time = point.timestamp
            if let span = spans[point.sourceID] {
                if time < span.lowerBound { spans[point.sourceID] = time...span.upperBound }
                else if time > span.upperBound { spans[point.sourceID] = span.lowerBound...time }
            } else { spans[point.sourceID] = time...time }
        }
        return spans
    }

    /// The location records with a reading inside the period, start and end included.
    public static func overlappingSources(_ temporal: TemporalSnapshot, start: Date, end: Date) -> Set<UUID> {
        guard start <= end else { return [] }
        return Set(sourceSpans(temporal.points).filter { $0.value.overlaps(start...end) }.keys)
    }

    /// How the dates `start`–`end` change `members`. `previous` is the period the trip was saved with (nil
    /// for a new trip): only a photo inside it that the new dates leave out leaves, so a photo the owner
    /// added from outside the period stays. Photos with no known time stay, and so do `keptMembers`.
    public func delta(members: Set<UUID>, previous: DateInterval?, start: Date, end: Date) -> TripPhotoPeriodDelta? {
        guard start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite, start <= end else { return nil }
        var inPeriod: Set<UUID> = [], joining: Set<UUID> = [], leaving: Set<UUID> = []
        for (id, time) in times where time >= start && time <= end {
            inPeriod.insert(id)
            if !members.contains(id), !elsewhere.contains(id), !takenOut.contains(id) { joining.insert(id) }
        }
        for id in members where !keptMembers.contains(id) && !inPeriod.contains(id) {
            guard let time = times[id] else { continue }
            if let previous, !previous.contains(time) { continue }
            leaving.insert(id)
        }
        return TripPhotoPeriodDelta(inPeriodIDs: inPeriod, joining: joining, leaving: leaving)
    }
}
