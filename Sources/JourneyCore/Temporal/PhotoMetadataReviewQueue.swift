import Foundation

/// One problem the owner can settle in the 사진 시간·위치 보정 screen: what is wrong in one sentence,
/// the fix the photos themselves suggest and why. Built deterministically from the trip's photos;
/// nothing here changes a photo.
public struct PhotoMetadataReviewItem: Identifiable, Equatable, Sendable {
    public enum Problem: Int, CaseIterable, Comparable, Sendable {
        case timeOutOfOrder, strangeLocation, missingLocation, cameraClock
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        public var title: String {
            switch self {
            case .timeOutOfOrder: String(localized: "시각이 앞뒤 사진과 맞지 않는 사진")
            case .strangeLocation: String(localized: "위치가 이상한 사진")
            case .missingLocation: String(localized: "위치가 없는 사진")
            case .cameraClock: String(localized: "시간대가 다른 카메라")
            }
        }
    }
    public enum Fix: Equatable, Sendable {
        /// The capture time the neighbouring photos put this photo at.
        case setTime(Date)
        /// The place the neighbouring photos put this photo at, with how far it may be off.
        case moveLocation(GeoCoordinate, radiusMeters: Double)
        /// One camera's clock moved by a whole number of quarter hours, for all its photos in the trip.
        case shiftClock(seconds: TimeInterval, photoIDs: [UUID])
    }
    public let id: String
    public let problem: Problem
    public let photoID: UUID
    public let time: Date?
    public let summary: String
    public let fix: Fix?
    public let fixReason: String
    /// The stored review candidate behind a location problem; nil for time and camera problems.
    public let suggestion: PhotoMetadataSuggestion?
    /// The photos the suggestion is based on, oldest first.
    public let referencePhotoIDs: [UUID]

    public init(id: String, problem: Problem, photoID: UUID, time: Date?, summary: String, fix: Fix?, fixReason: String,
                suggestion: PhotoMetadataSuggestion?, referencePhotoIDs: [UUID]) {
        self.id = id; self.problem = problem; self.photoID = photoID; self.time = time; self.summary = summary
        self.fix = fix; self.fixReason = fixReason; self.suggestion = suggestion; self.referencePhotoIDs = referencePhotoIDs
    }

    /// The action title, as the button says it.
    public var fixTitle: String? {
        switch fix {
        case .setTime: String(localized: "앞뒤에 맞추기")
        case .moveLocation: String(localized: "추정 위치로 옮기기")
        case .shiftClock(let seconds, let ids):
            seconds < 0 ? String(localized: "\(String(describing: ids.count))장 모두 \(String(describing: PhotoMetadataReviewQueue.duration(abs(seconds)))) 앞당기기")
                : String(localized: "\(String(describing: ids.count))장 모두 \(String(describing: PhotoMetadataReviewQueue.duration(abs(seconds)))) 늦추기")
        case nil: nil
        }
    }
}

public enum PhotoMetadataReviewQueue {
    /// What the queue needs to know about one trip photo.
    public struct Sample: Sendable {
        public let id: UUID
        public let relativePath: String
        public let sourceID: UUID
        public let camera: String
        public let time: Date?
        /// Only a position the photo itself recorded.
        public let gps: GeoCoordinate?
        /// A capture time the owner typed; never second-guessed.
        public let ownerTime: Bool
        public init(id: UUID, relativePath: String, sourceID: UUID, camera: String?, time: Date?, gps: GeoCoordinate?, ownerTime: Bool) {
            self.id = id; self.relativePath = relativePath; self.sourceID = sourceID
            self.camera = camera?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.time = time; self.gps = gps; self.ownerTime = ownerTime
        }
        var filename: String { (relativePath as NSString).lastPathComponent }
    }

    /// Every problem, one item per photo, most specific first: a wrong time explains a strange place.
    /// `placed` photos already sit on the map by their neighbours and need no decision.
    public static func items(samples: [Sample], suggestions: [PhotoMetadataSuggestion], placed: Set<UUID>,
                             accuracy: (UUID) -> Double?, timeLabel: (Date) -> String) -> [PhotoMetadataReviewItem] {
        var result = sequenceItems(samples, timeLabel: timeLabel)
        var taken = Set(result.map(\.photoID))
        for suggestion in suggestions where !taken.contains(suggestion.target.photoID) {
            guard let item = locationItem(suggestion, placed: placed, accuracy: accuracy, timeLabel: timeLabel) else { continue }
            result.append(item); taken.insert(item.photoID)
        }
        result += cameraItems(samples)
        return result.sorted { a, b in
            if a.problem != b.problem { return a.problem < b.problem }
            let x = a.time ?? .distantFuture, y = b.time ?? .distantFuture
            return x == y ? a.id < b.id : x < y
        }
    }

    // MARK: Time out of order

    /// A photo whose time does not fit between the photos the same camera numbered just before and
    /// after it, while those two agree with each other. A group where many photos disagree is left
    /// alone: it is more likely two devices sharing a file prefix than many wrong clocks.
    static func sequenceItems(_ samples: [Sample], timeLabel: (Date) -> String) -> [PhotoMetadataReviewItem] {
        struct Key: Hashable { let source: UUID; let folder, camera, prefix: String }
        struct Frame { let number: Int; let sample: Sample }
        var groups: [Key: [Frame]] = [:]
        for sample in samples {
            let path = sample.relativePath as NSString
            let stem = (path.lastPathComponent as NSString).deletingPathExtension
            let digits = String(stem.reversed().prefix { $0.isASCII && $0.isNumber }.reversed())
            guard digits.count >= 3, digits.count <= 9, let number = Int(digits) else { continue }
            let key = Key(source: sample.sourceID, folder: path.deletingLastPathComponent, camera: sample.camera,
                          prefix: String(stem.dropLast(digits.count)).lowercased())
            groups[key, default: []].append(.init(number: number, sample: sample))
        }
        let tolerance: TimeInterval = 10 * 60, gap = 3
        var result: [PhotoMetadataReviewItem] = []
        for frames in groups.values where frames.count >= 3 {
            let sorted = frames.sorted { $0.number == $1.number ? $0.sample.id.uuidString < $1.sample.id.uuidString : $0.number < $1.number }
            var flagged: [PhotoMetadataReviewItem] = []
            for (index, frame) in sorted.enumerated() where !frame.sample.ownerTime {
                // The nearest differently numbered photos with a time on either side.
                // The search stops at the numbering gap, so it stays short however large the group is.
                var before: Frame?, after: Frame?
                var cursor = index - 1
                while cursor >= 0, frame.number - sorted[cursor].number <= gap, before == nil {
                    if sorted[cursor].number < frame.number, sorted[cursor].sample.time != nil { before = sorted[cursor] }
                    cursor -= 1
                }
                cursor = index + 1
                while cursor < sorted.count, sorted[cursor].number - frame.number <= gap, after == nil {
                    if sorted[cursor].number > frame.number, sorted[cursor].sample.time != nil { after = sorted[cursor] }
                    cursor += 1
                }
                guard let before, let after, let start = before.sample.time, let end = after.sample.time,
                      start <= end, end.timeIntervalSince(start) <= 3 * 3600 else { continue }
                let summary: String
                if let time = frame.sample.time {
                    if time < start - tolerance { summary = String(localized: "앞 사진보다 \(String(describing: duration(start.timeIntervalSince(time)))) 빠릅니다.") }
                    else if time > end + tolerance { summary = String(localized: "뒤 사진보다 \(String(describing: duration(time.timeIntervalSince(end)))) 늦습니다.") }
                    else { continue }
                } else { summary = String(localized: "촬영 시각이 기록되지 않았습니다.") }
                let fixed = Date(timeIntervalSinceReferenceDate: ((start.timeIntervalSinceReferenceDate + end.timeIntervalSinceReferenceDate) / 2).rounded())
                flagged.append(.init(id: "time:\(frame.sample.id.uuidString):\(frame.sample.time.map { Int($0.timeIntervalSince1970) } ?? 0)",
                    problem: .timeOutOfOrder, photoID: frame.sample.id, time: frame.sample.time ?? fixed, summary: summary, fix: .setTime(fixed),
                    fixReason: String(localized: "같은 카메라의 파일 번호로 보면 앞 사진 \(String(describing: before.sample.filename))(\(String(describing: timeLabel(start))))과 뒤 사진 \(String(describing: after.sample.filename))(\(String(describing: timeLabel(end)))) 사이에 찍었습니다. 그 사이인 \(String(describing: timeLabel(fixed)))로 맞춥니다."),
                    suggestion: nil, referencePhotoIDs: [before.sample.id, after.sample.id]))
            }
            if flagged.count <= max(2, sorted.count / 20) { result += flagged }
        }
        return result
    }

    // MARK: Strange or missing location

    static func locationItem(_ suggestion: PhotoMetadataSuggestion, placed: Set<UUID>, accuracy: (UUID) -> Double?,
                             timeLabel: (Date) -> String) -> PhotoMetadataReviewItem? {
        let target = suggestion.target
        // Photos with no capture time are not on the route; auto-placed ones are already on the map.
        guard let time = target.time else { return nil }
        let problem: PhotoMetadataReviewItem.Problem
        switch suggestion.issue {
        case .suspectLocation: problem = .strangeLocation
        case .missingLocation: guard !placed.contains(target.photoID) else { return nil }; problem = .missingLocation
        case .missingTime, .missingTimeAndLocation: return nil
        }
        let references = (suggestion.references + (suggestion.simultaneousContext?.comparisonNeighbors ?? []))
            .filter { $0.photoID != target.photoID }
        let timed = references.filter { $0.time != nil }.sorted { $0.time! < $1.time! }
        let summary: String
        if problem == .missingLocation {
            summary = String(localized: "위치 기록이 없습니다.")
        } else if suggestion.method == PhotoMetadataSuggestion.coarseFixMethod, let error = accuracy(target.photoID) {
            summary = String(localized: "기기가 기록한 위치 오차가 약 \(String(describing: distance(error)))입니다.")
        } else if let here = target.coordinate,
                  let nearest = timed.filter({ $0.coordinate != nil }).min(by: { abs($0.time!.timeIntervalSince(time)) < abs($1.time!.timeIntervalSince(time)) }),
                  let there = nearest.coordinate {
            let seconds = abs(nearest.time!.timeIntervalSince(time)), meters = GeoMath.distance(here, there)
            summary = seconds < 1 ? String(localized: "같은 시각에 찍은 다른 사진에서 \(String(describing: distance(meters))) 떨어진 위치입니다.")
                : String(localized: "\(String(describing: duration(seconds))) 만에 \(String(describing: distance(meters)))를 이동한 위치입니다.")
        } else {
            summary = String(localized: "앞뒤 사진의 위치와 맞지 않습니다.")
        }
        let before = timed.last { $0.time! <= time }, after = timed.first { $0.time! > time }
        let fix: PhotoMetadataReviewItem.Fix?
        let reason: String
        if let proposed = suggestion.proposedCoordinate, let radius = suggestion.radiusMeters, radius > 0, radius <= 100_000 {
            fix = .moveLocation(proposed, radiusMeters: radius)
            let around: String
            switch (before?.time, after?.time) {
            case let (start?, end?): around = String(localized: "앞 사진(\(String(describing: timeLabel(start))))과 뒤 사진(\(String(describing: timeLabel(end)))) 위치로 추정했습니다.")
            case let (start?, nil): around = String(localized: "앞 사진(\(String(describing: timeLabel(start)))) 위치로 추정했습니다.")
            case let (nil, end?): around = String(localized: "뒤 사진(\(String(describing: timeLabel(end)))) 위치로 추정했습니다.")
            case (nil, nil): around = String(localized: "앞뒤 사진으로 추정한 위치입니다.")
            }
            reason = around + " " + String(localized: "반경 약 \(String(describing: distance(radius))) 안입니다.")
        } else {
            fix = nil
            reason = problem == .missingLocation ? String(localized: "앞뒤 사진만으로는 위치를 짐작할 수 없습니다.")
                : String(localized: "앞뒤 사진만으로는 맞는 위치를 정할 수 없습니다. 다른 사람이 보낸 사진일 수도 있습니다.")
        }
        return .init(id: "place:\(suggestion.id)", problem: problem, photoID: target.photoID, time: time, summary: summary,
            fix: fix, fixReason: reason, suggestion: suggestion, referencePhotoIDs: [before, after].compactMap { $0?.photoID })
    }

    /// A photo the owner opened on purpose: the queue's own item when it has one, otherwise one that
    /// only offers the manual corrections.
    public static func manualItem(_ suggestion: PhotoMetadataSuggestion, accuracy: (UUID) -> Double?,
                                  timeLabel: (Date) -> String) -> PhotoMetadataReviewItem {
        if let item = locationItem(suggestion, placed: [], accuracy: accuracy, timeLabel: timeLabel) { return item }
        let target = suggestion.target
        return .init(id: "manual:\(suggestion.id)", problem: target.coordinate == nil ? .missingLocation : .strangeLocation,
            photoID: target.photoID, time: target.time,
            summary: target.time == nil ? String(localized: "촬영 시각이 기록되지 않았습니다.") : String(localized: "앞뒤 사진과 어긋난 점은 찾지 못했습니다."),
            fix: nil, fixReason: String(localized: "맞는 시각이나 장소를 알면 아래 ‘직접 고치기’에서 정하세요."),
            suggestion: suggestion, referencePhotoIDs: [])
    }

    // MARK: Camera clock

    /// A camera whose clock is off by whole quarter hours (a time zone it was left on). The camera
    /// with the most located photos (or, without any, the most photos) is the reference and is
    /// never moved. A camera with its own GPS is judged by place: its photos land where the other
    /// cameras were only after the shift. A camera without GPS is judged by time: its shooting
    /// moments line up with the reference camera's only after the shift. Either way a shift only
    /// counts when shifts an hour or more away do not fit nearly as well: photos taken in one place
    /// all day, or all day long, fit any shift and prove nothing.
    static func cameraItems(_ samples: [Sample]) -> [PhotoMetadataReviewItem] {
        struct Key: Hashable { let source: UUID; let camera: String }
        struct Fix { let time: Date; let gps: GeoCoordinate; let key: Key }
        let timed = samples.filter { !$0.camera.isEmpty && $0.time != nil && !$0.ownerTime }
        let byCamera = Dictionary(grouping: timed) { Key(source: $0.sourceID, camera: $0.camera) }
        guard byCamera.count >= 2 else { return [] }
        let located = timed.compactMap { s -> Fix? in
            s.gps.map { .init(time: s.time!, gps: $0, key: .init(source: s.sourceID, camera: s.camera)) }
        }.sorted { $0.time < $1.time }
        let locatedByCamera = Dictionary(grouping: located, by: \.key)
        func larger<T>(_ a: (key: Key, value: [T]), _ b: (key: Key, value: [T])) -> Bool {
            a.value.count == b.value.count ? a.key.camera > b.key.camera : a.value.count < b.value.count
        }
        guard let reference = locatedByCamera.max(by: larger)?.key ?? byCamera.max(by: larger)?.key else { return [] }
        let quarters = (-56...56).filter { abs($0) >= 2 }.map { Double($0) * 900 }
        typealias Score = (shift: TimeInterval, count: Int, gap: TimeInterval)
        /// The best shift when it is clearly better than its own time and than shifts an hour away.
        func decided(_ scores: [Score], own: Int, probes: Int, minimumShare: Double, margin: Double,
                     rivalGap: TimeInterval, rivalRatio: Double) -> Score? {
            guard let best = scores.max(by: { a, b in
                a.count != b.count ? a.count < b.count : a.gap != b.gap ? a.gap > b.gap : abs(a.shift) > abs(b.shift)
            }) else { return nil }
            let rival = scores.filter { abs($0.shift - best.shift) >= rivalGap }.map(\.count).max() ?? 0
            let share = Double(best.count) / Double(probes), ownShare = Double(own) / Double(probes)
            guard best.count >= 5, share >= minimumShare, share >= ownShare + margin,
                  Double(rival) <= Double(best.count) * rivalRatio else { return nil }
            return best
        }
        /// At most `limit` evenly spread items stand for the camera.
        func spread<T>(_ all: [T], _ limit: Int) -> [T] { stride(from: 0, to: all.count, by: max(1, all.count / limit)).map { all[$0] } }
        var result: [PhotoMetadataReviewItem] = []
        var judged: Set<Key> = [reference]
        func item(_ key: Key, _ best: Score, reason: (String, String) -> String) {
            let photoIDs = (byCamera[key] ?? []).map(\.id)
            guard let first = (byCamera[key] ?? []).min(by: { $0.time! < $1.time! }) else { return }
            let ahead = best.shift < 0, amount = duration(abs(best.shift))
            result.append(.init(id: "camera:\(key.source.uuidString):\(key.camera):\(Int(best.shift))", problem: .cameraClock,
                photoID: (byCamera[key] ?? []).first { $0.gps != nil }?.id ?? first.id, time: first.time,
                summary: ahead ? String(localized: "\(String(describing: key.camera)) 카메라의 시계가 \(String(describing: amount)) 빠릅니다.")
                    : String(localized: "\(String(describing: key.camera)) 카메라의 시계가 \(String(describing: amount)) 느립니다."),
                fix: .shiftClock(seconds: best.shift, photoIDs: photoIDs),
                fixReason: reason(amount, ahead ? String(localized: "앞당기면") : String(localized: "늦추면")), suggestion: nil, referencePhotoIDs: []))
        }

        // By place: cameras with at least five photos of their own GPS.
        let window: TimeInterval = 15 * 60, near = 2_000.0
        for (key, own) in locatedByCamera where own.count >= 5 && key != reference {
            judged.insert(key)
            let others = located.filter { $0.key != key }
            guard others.count >= 5 else { continue }
            let times = others.map(\.time)
            let probe = spread(own, 200)
            /// How many probes have another camera's photo nearby in place and time, and how far in
            /// time those matches are in all (the closer, the better the shift).
            func matches(_ shift: TimeInterval) -> (count: Int, gap: TimeInterval) {
                probe.reduce((0, 0)) { total, fix in
                    let moment = fix.time.addingTimeInterval(shift)
                    var index = firstIndex(times, notBefore: moment - window), checked = 0
                    var closest: TimeInterval?
                    while index < times.count, times[index] <= moment + window, checked < 30 {
                        if GeoMath.distance(others[index].gps, fix.gps) <= near {
                            closest = min(closest ?? .infinity, abs(times[index].timeIntervalSince(moment)))
                        }
                        index += 1; checked += 1
                    }
                    return closest.map { (total.0 + 1, total.1 + $0) } ?? total
                }
            }
            // The camera's own time and every shift are scored side by side, joined in order.
            let scored = ParallelWork.mapInOrder([0] + quarters) { matches($0) }
            let atOwnTime = scored[0].count
            guard let best = decided(zip(quarters, scored.dropFirst()).map { shift, m -> Score in (shift, m.count, m.gap) },
                                     own: atOwnTime, probes: probe.count, minimumShare: 0.6, margin: 0.4,
                                     rivalGap: 7200, rivalRatio: 0.5) else { continue }
            item(key, best) { amount, verb in
                String(localized: "위치가 있는 사진 \(String(describing: probe.count))장 가운데 \(String(describing: best.count))장이 \(String(describing: amount)) \(String(describing: verb)) 다른 카메라 사진과 같은 곳에서 찍은 것이 됩니다. 지금 시각으로는 \(String(describing: atOwnTime))장만 맞습니다.")
            }
        }

        // By time: the other cameras, compared with the moments the reference camera took photos.
        let referenceTimes = (byCamera[reference] ?? []).compactMap(\.time).sorted()
        guard referenceTimes.count >= 10 else { return result }
        let burst: TimeInterval = 5 * 60
        for (key, own) in byCamera where !judged.contains(key) && own.count >= 10 {
            let probe = spread(own.compactMap(\.time).sorted(), 300)
            /// How many probes fall within five minutes of a reference photo, and how far in all.
            func matches(_ shift: TimeInterval) -> (count: Int, gap: TimeInterval) {
                probe.reduce((0, 0)) { total, time in
                    let moment = time.addingTimeInterval(shift)
                    let index = firstIndex(referenceTimes, notBefore: moment)
                    let closest = [index - 1, index].filter(referenceTimes.indices.contains)
                        .map { abs(referenceTimes[$0].timeIntervalSince(moment)) }.min() ?? .infinity
                    return closest <= burst ? (total.0 + 1, total.1 + closest) : total
                }
            }
            // The camera's own time and every shift are scored side by side, joined in order.
            let scored = ParallelWork.mapInOrder([0] + quarters) { matches($0) }
            let atOwnTime = scored[0].count
            guard let best = decided(zip(quarters, scored.dropFirst()).map { shift, m -> Score in (shift, m.count, m.gap) },
                                     own: atOwnTime, probes: probe.count, minimumShare: 0.5, margin: 0.3,
                                     rivalGap: 3600, rivalRatio: 0.6) else { continue }
            item(key, best) { amount, verb in
                String(localized: "사진 \(String(describing: probe.count))장 가운데 \(String(describing: best.count))장이 \(String(describing: amount)) \(String(describing: verb)) \(String(describing: reference.camera))로 찍은 사진과 5분 안쪽으로 겹칩니다. 지금 시각으로는 \(String(describing: atOwnTime))장만 겹칩니다.")
            }
        }
        return result
    }

    /// The first index of sorted `times` at or after `moment`.
    private static func firstIndex(_ times: [Date], notBefore moment: Date) -> Int {
        var low = 0, high = times.count
        while low < high { let mid = (low + high) / 2; if times[mid] < moment { low = mid + 1 } else { high = mid } }
        return low
    }

    /// The clock setting that moves one photo's time by `seconds`. A photo whose clock cannot simply be
    /// shifted (no recorded zone, or a time the owner typed) gets the moved time written down instead.
    public static func shiftedParameters(_ metadata: PhotoMetadata, current: ClockParameters?, time: Date,
                                         by seconds: TimeInterval, zoneID: String) -> ClockParameters {
        if current?.reportedCaptureTime == nil {
            let base = current ?? ClockParameters()
            let moved = ClockParameters(timeZoneID: base.timeZoneID, repeatedTime: base.repeatedTime,
                offsetSeconds: base.offsetSeconds + seconds, driftPPM: base.driftPPM, anchor: base.anchor)
            if let corrected = try? CameraClock.resolve(metadata, parameters: moved).corrected,
               abs(corrected.timeIntervalSince(time.addingTimeInterval(seconds))) < 1 { return moved }
        }
        return ClockParameters(timeZoneID: zoneID, reportedCaptureTime: time.addingTimeInterval(seconds))
    }

    // MARK: Words

    /// "3시간", "1시간 20분", "15분", "40초".
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return String(localized: "\(String(describing: total))초") }
        let minutes = (total + 30) / 60
        let days = minutes / 1440, hours = minutes % 1440 / 60, rest = minutes % 60
        return [days > 0 ? AppLanguage.days(days) : nil, hours > 0 ? String(localized: "\(String(describing: hours))시간") : nil, rest > 0 ? String(localized: "\(String(describing: rest))분") : nil]
            .compactMap { $0 }.joined(separator: " ")
    }

    /// "900 km", "1.2 km", "350 m".
    public static func distance(_ meters: Double) -> String {
        if meters >= 10_000 { return "\(Int((meters / 1000).rounded())) km" }
        if meters >= 1_000 { return String(format: "%.1f km", meters / 1000) }
        return "\(Int(meters.rounded())) m"
    }
}
