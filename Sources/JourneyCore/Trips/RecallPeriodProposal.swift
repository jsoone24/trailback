import Foundation

/// An editable new-trip suggestion from catalog evidence. Never assigns a camera timezone or changes records.
public struct RecallPeriodProposal: Equatable, Sendable {
    public enum Basis: Equatable, Sendable { case locationEvidence, photoClocks, noKnownTimes, rangeTooWide }
    /// End is inclusive, matching TravelTrip. Photo-based proposals end on the last second of a civil day.
    public let interval: DateInterval?
    public let basis: Basis
    public let knownPhotoCount: Int
    public let unresolvedPhotoCount: Int
    /// The photos the proposal is about, which the new trip starts with selected.
    public let photoIDs: Set<UUID>
    /// The zone the period's days are read in.
    public let timeZoneID: String

    public static func make(photos: [PhotoRecord], temporal: TemporalSnapshot, timeZone: TimeZone,
                            width: Int = RoutingTuning.workers) -> Self {
        let clocks = latestClocks(temporal)
        let resolvedTimes = perPhoto(photos, width: width) { photo -> Date? in
            guard let resolved = try? CameraClock.resolve(photo.metadata, parameters: clocks[photo.id]?.parameters),
                  let time = resolved.corrected, usable(time) else { return nil }
            return time
        }.compactMap { $0 }
        // When no photo carries a UTC offset or a correction (older phones and cameras), suggest
        // dates from the wall clock read in the proposed zone. The owner still confirms the period.
        // Photos with a known time are never mixed with assumed ones.
        let zoneID = timeZone.identifier
        let photoTimes = !resolvedTimes.isEmpty ? resolvedTimes : perPhoto(photos, width: width) { photo -> Date? in
            guard clocks[photo.id] == nil, photo.metadata.timezoneOffset == nil,
                  let assumed = (try? CameraClock.resolve(photo.metadata, parameters: ClockParameters(timeZoneID: zoneID)))?.corrected,
                  usable(assumed) else { return nil }
            return assumed
        }.compactMap { $0 }
        // A library holds several trips. Location records from another journey must not set
        // this one's period, so only records no further from these photos than a trip's own gap count.
        let photoSpan = photoTimes.min().flatMap { first in photoTimes.max().map { (first.addingTimeInterval(-tripGap), $0.addingTimeInterval(tripGap)) } }
        let trackTimes = temporal.points.map(\.timestamp).filter(usable).filter { time in
            photoSpan.map { time >= $0.0 && time <= $0.1 } ?? true
        }
        let times = trackTimes.isEmpty ? photoTimes : trackTimes
        let known = photoTimes.count, unresolved = photos.count - known
        let ids = Set(photos.map(\.id))
        guard let first = times.min(), let last = times.max() else {
            return Self(interval: nil, basis: .noKnownTimes, knownPhotoCount: known, unresolvedPhotoCount: unresolved, photoIDs: ids, timeZoneID: zoneID)
        }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let startDay = calendar.startOfDay(for: first), endDay = calendar.startOfDay(for: last)
        guard let count = calendar.dateComponents([.day], from: startDay, to: endDay).day,
              (0..<3660).contains(count), let lastDay = calendar.dateInterval(of: .day, for: last) else {
            return Self(interval: nil, basis: .rangeTooWide, knownPhotoCount: known, unresolvedPhotoCount: unresolved, photoIDs: ids, timeZoneID: zoneID)
        }
        let interval = trackTimes.isEmpty ? DateInterval(start: startDay, end: lastDay.end.addingTimeInterval(-1)) : DateInterval(start: first, end: last)
        return Self(interval: interval, basis: trackTimes.isEmpty ? .photoClocks : .locationEvidence,
            knownPhotoCount: known, unresolvedPhotoCount: unresolved, photoIDs: ids, timeZoneID: zoneID)
    }

    /// A pause in photos longer than this starts another trip. Within a trip the longest quiet
    /// stretch is usually a travel or rest day: a night, a day without photos and another night
    /// stay under two days. Between two trips the owner is home for days or weeks. The margin also
    /// absorbs the error of reading a clock without a recorded zone as UTC (at most 14 hours).
    static let tripGap: TimeInterval = 48 * 3600

    /// The new-trip suggestion for photos not in a trip yet: they are split into journeys at long
    /// pauses, and the one holding `photoID` (when it is among them) or else the latest is proposed,
    /// with only its photos selected and its days read in the zone where its photos were taken.
    public static func propose(photos: [PhotoRecord], temporal: TemporalSnapshot, around photoID: UUID? = nil,
                               fallbackTimeZone: TimeZone) -> Self {
        let clocks = latestClocks(temporal)
        let journeys = candidates(photos, clocks: clocks)
        guard !journeys.isEmpty else { return make(photos: photos, temporal: temporal, timeZone: fallbackTimeZone) }
        let chosen = journeys.first { group in group.contains { $0.id == photoID } } ?? journeys[journeys.count - 1]
        // A photo with no time goes with its folder, but only when the folder's timed photos are all this journey's.
        let chosenIDs = Set(chosen.map(\.id))
        let elsewhere = Set(journeys.joined().filter { !chosenIDs.contains($0.id) }.map(\.sourceID))
        let folders = Set(chosen.map(\.sourceID)).subtracting(elsewhere)
        let timed = Set(journeys.joined().map(\.id))
        let untimed = photos.filter { !timed.contains($0.id) && folders.contains($0.sourceID) }
        let zone = timeZone(for: chosen, clocks: clocks, fallback: fallbackTimeZone)
        return make(photos: chosen + untimed, temporal: temporal, timeZone: zone)
    }

    /// Photos with a time, in time order and split at every pause longer than `tripGap`. A clock
    /// without a recorded zone or correction is read as UTC: close enough to tell trips apart.
    static func candidates(_ photos: [PhotoRecord], clocks: [UUID: ClockRevision], width: Int = RoutingTuning.workers) -> [[PhotoRecord]] {
        let found: [(PhotoRecord, Date)?] = perPhoto(photos, width: width) { photo -> (PhotoRecord, Date)? in
            if let time = try? CameraClock.resolve(photo.metadata, parameters: clocks[photo.id]?.parameters).corrected {
                return usable(time) ? (photo, time) : nil
            }
            guard clocks[photo.id] == nil, photo.metadata.timezoneOffset == nil,
                  let key = CameraClock.dialKey(photo.metadata.capturedAt) else { return nil }
            let time = Date(timeIntervalSinceReferenceDate: key)
            return usable(time) ? (photo, time) : nil
        }
        let timed = found.compactMap { $0 }.sorted { $0.1 == $1.1 ? $0.0.id.uuidString < $1.0.id.uuidString : $0.1 < $1.1 }
        var groups: [[PhotoRecord]] = [], last: Date?
        for (photo, time) in timed {
            if let last, time.timeIntervalSince(last) <= tripGap { groups[groups.count - 1].append(photo) } else { groups.append([photo]) }
            last = time
        }
        return groups
    }

    /// The zone most of these photos were taken in: by each photo's position, else the zone its
    /// clock was set to, else its recorded UTC offset (named after a known zone with that offset at
    /// that moment, when there is one). `fallback` only when no photo says anything.
    static func timeZone(for photos: [PhotoRecord], clocks: [UUID: ClockRevision], fallback: TimeZone,
                         width: Int = RoutingTuning.workers) -> TimeZone {
        var named: [String: Int] = [:], offsets: [(seconds: Int, at: Date)] = []
        var places: [String: String?] = [:]
        let times = perPhoto(photos, width: width) { photo in
            try? CameraClock.resolve(photo.metadata, parameters: clocks[photo.id]?.parameters).corrected
        }
        for (photo, time) in zip(photos, times) {
            let statedID = clocks[photo.id]?.parameters?.timeZoneID.flatMap { TimeZone(identifier: $0) != nil ? $0 : nil }
            let recorded = CameraClock.offsetZone(photo.metadata.timezoneOffset)
            // The offset the photo's clock was read in: the zone the owner gave it, else the one it recorded.
            let clockOffset = time.flatMap { time in
                statedID.flatMap { TimeZone(identifier: $0)?.secondsFromGMT(for: time) } ?? recorded?.secondsFromGMT()
            }
            if let latitude = photo.metadata.latitude, let longitude = photo.metadata.longitude,
               let point = try? GeoCoordinate(latitude: latitude, longitude: longitude) {
                // Nearby photos share one lookup: moving a tenth of a degree (about 11 km) changes the zone only at a border.
                let cell = "\((latitude * 10).rounded()),\((longitude * 10).rounded())"
                if places[cell] == nil { places[cell] = .some(LocationTimeZone.identifier(near: point)) }
                // The nearest listed city can be across a border (a town just over the line reads as the neighbouring country's city), so a place zone
                // counts only when it agrees with the clock's own offset; otherwise that offset votes.
                if let id = places[cell] ?? nil,
                   time.map({ time in clockOffset.map { TimeZone(identifier: id)?.secondsFromGMT(for: time) == $0 } ?? true }) ?? true {
                    named[id, default: 0] += 1; continue
                }
            }
            if let id = statedID { named[id, default: 0] += 1; continue }
            if let recorded, let time { offsets.append((recorded.secondsFromGMT(), time)) }
        }
        let choices = named.keys.sorted() + (named[fallback.identifier] == nil ? [fallback.identifier] : [])
        for offset in offsets {
            let id = choices.first { TimeZone(identifier: $0)?.secondsFromGMT(for: offset.at) == offset.seconds }
                ?? DeviceClockZones.fixedZoneID(offset: offset.seconds)
            named[id, default: 0] += 1
        }
        let best = named.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }
        return best.flatMap { TimeZone(identifier: $0.key) } ?? fallback
    }

    /// `body` of every photo, in the order of `photos`: each photo's clock is read on its own, so the
    /// photos are worked through in runs side by side and the runs joined in order.
    private static func perPhoto<Value>(_ photos: [PhotoRecord], width: Int, _ body: (PhotoRecord) -> Value) -> [Value] {
        let run = max(512, photos.count / (RoutingTuning.workers * 4) + 1)
        return ParallelWork.mapInOrder(Array(stride(from: 0, to: photos.count, by: run)), width: width) { first in
            photos[first..<min(first + run, photos.count)].map(body)
        }.flatMap { $0 }
    }

    private static func latestClocks(_ temporal: TemporalSnapshot) -> [UUID: ClockRevision] {
        var clocks: [UUID: ClockRevision] = [:]
        for revision in temporal.clockRevisions { clocks[revision.photoID] = revision }
        return clocks
    }

    private static func usable(_ date: Date) -> Bool {
        let seconds = date.timeIntervalSince1970
        return seconds.isFinite && seconds >= -62_135_596_800 && seconds < 253_402_300_800
    }
}
