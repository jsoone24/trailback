import Foundation

/// Photos taken at one place, found by time and position alone (no place data, any region).
///
/// A stay is a stretch of photos in capture order that keep within `coreMeters` of their centre. A
/// photo recorded farther off, while the photos before and after it are back at the centre, is the
/// noise of a phone indoors or in a tall building: it stays in the stay, "snapped", and can be shown
/// at the centre with its recorded position kept beside it. Only a departure the next photo confirms
/// (or the end of the photos) ends a stay. The centre is one of the photos' own positions: the one
/// nearest the accuracy-weighted median, so the map never stands a photo where no photo was.
/// The owner's photo blocks are taken as they are: each is one stay, cut out of the app's.
public enum RecallPhotoStays {
    public struct Sample: Equatable, Sendable {
        public let id: UUID
        public let time: Date
        public let coordinate: GeoCoordinate
        /// Horizontal error in metres when known.
        public let accuracyMeters: Double?
        /// What took the reading (a camera): readings one camera repeats at one spot count once,
        /// so a camera that kept one fix for an hour does not outweigh the phones.
        public let reader: String
        /// A reading a stay can rest on: a recorded or owner-set position, not a rough or estimated one.
        /// A rough reading joins a stay it lies in but never bridges a pause, starts a stay or sets its centre.
        public let firm: Bool
        /// Inside or outside, as the local model read the photo; nil when unread or neither.
        public let setting: Setting?
        public init(id: UUID, time: Date, coordinate: GeoCoordinate, accuracyMeters: Double?, reader: String,
                    firm: Bool = true, setting: Setting? = nil) {
            self.id = id; self.time = time; self.coordinate = coordinate; self.accuracyMeters = accuracyMeters; self.reader = reader
            self.firm = firm; self.setting = setting
        }
    }

    public enum Setting: Equatable, Sendable {
        case indoor, outdoor
        /// The local model's scene setting as inside or outside; a vehicle, an airport or a cabin is neither.
        public init?(scene: String) {
            switch scene {
            case "indoor": self = .indoor
            case "nature", "street", "water": self = .outdoor
            default: return nil
            }
        }
    }

    public struct Stay: Equatable, Sendable {
        /// Every photo of the stay in capture order, snapped ones included.
        public let photoIDs: [UUID]
        public let centre: GeoCoordinate
        /// The photo whose own position the centre is.
        public let centrePhotoID: UUID
        public let start: Date
        public let end: Date
        /// Photos recorded farther than `coreMeters` from the centre, with how far off they were recorded.
        public let snapped: [UUID: Double]
        /// The owner's photo block the stay is, when it is one.
        public let ownerCellID: UUID?
        /// Whether the owner chose where the block stands: then every photo of it stands there.
        public var placedByOwner = false
    }

    /// How far from the centre a photo of the stay may be recorded, plus its own stated error.
    public static let coreMeters = 120.0
    /// The farthest a lone photo may be recorded from the centre and still be taken as the stay's noise.
    public static let noiseMeters = 300.0
    /// A stay holds at least this many photos over at least this long.
    public static let minimumPhotos = 3
    public static let minimumSeconds = 5.0 * 60
    /// A longer pause between photos ends a stay (as in the trip analysis).
    public static let maximumGapSeconds = 10.0 * 60
    /// Photos that show the stay's place (`looksLikeStay`) may be recorded this far off and still be
    /// its noise: no farther than a lone photo may (`noiseMeters`). Strays that show the same place
    /// typically lie within about 170 m; a feature matches what a photo shows, not where the
    /// camera stood, so a landmark photographed along a longer walk must not pull the walk in.
    public static let lookalikeMeters = noiseMeters
    /// At most this many photos in a row may be recorded off while they show the stay's place, and only
    /// when a photo back at the centre follows them: a departure does not come back. A content merge
    /// is usually a single photo; a phone's jump indoors spans a few.
    public static let lookalikeRun = 3
    /// A pause of at least this long between photos where the photos before it were read as taken inside
    /// and those after it outside (or the other way round) ends a stay: going into a building is a visit
    /// of its own. Each side needs `settingPhotos` read photos, `settingShare` of them agreeing.
    public static let settingPauseSeconds = 2.0 * 60
    public static let settingPhotos = 3
    public static let settingShare = 0.75

    /// - Parameters:
    ///   - samples: located photos, any order.
    ///   - ownerRuns: the owner's photo blocks (`JournalPhotoRuns.Run.owner`): each becomes one stay
    ///     of its located photos, whatever their spread, and cuts the app's stays around it.
    ///   - looksLikeStay: whether a photo recorded off the stay clearly shows the place of the stay's
    ///     photos given (those at its centre, latest last), from what the photos show
    ///     (`PhotoSamePlace`). Nil judges by position alone.
    public static func stays(_ samples: [Sample], ownerRuns: [(cellID: UUID, photoIDs: [UUID])] = [],
        looksLikeStay: ((_ sampleID: UUID, _ stayIDs: [UUID]) -> Bool)? = nil, width: Int = RoutingTuning.workers) -> [Stay] {
        let ordered = samples.sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
        var byID: [UUID: Sample] = [:]
        for sample in ordered where byID[sample.id] == nil { byID[sample.id] = sample }
        // Each stay's members, the owner's first, in the order found; the stays are made of them afterwards.
        var found: [(members: [Sample], owner: UUID?)] = []
        var owned = Set<UUID>(), cuts: [DateInterval] = []
        for run in ownerRuns {
            let members = run.photoIDs.compactMap { byID[$0] }.filter { !owned.contains($0.id) }
                .sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
            guard members.count >= 2, let first = members.first, let last = members.last else { continue }
            owned.formUnion(members.map(\.id))
            cuts.append(DateInterval(start: first.time, end: last.time))
            found.append((members, run.cellID))
        }
        func cut(_ a: Sample, _ b: Sample) -> Bool { cuts.contains { $0.start > a.time && $0.start <= b.time || $0.end >= a.time && $0.end < b.time } }

        let pool = ordered.filter { !owned.contains($0.id) }
        var current: [Sample] = [], centre: GeoCoordinate?
        func close() {
            // Rough readings after the last firm one add nothing to the stay, not even its end.
            while current.last?.firm == false { current.removeLast() }
            if current.filter(\.firm).count >= minimumPhotos, let first = current.first, let last = current.last,
               last.time.timeIntervalSince(first.time) >= minimumSeconds {
                found.append((current, nil))
            }
            current = []; centre = nil
        }
        var index = 0
        while index < pool.count {
            let sample = pool[index]
            // A pause is measured from the last firm reading: a rough one in between does not bridge it.
            if let last = current.last, let anchor = current.last(where: \.firm) ?? current.last,
               sample.time.timeIntervalSince(anchor.time) > maximumGapSeconds || cut(last, sample) { close() }
            guard sample.firm else {
                if let here = centre, inside(sample, here) { current.append(sample) }
                index += 1; continue
            }
            if let last = current.last(where: \.firm), sample.time.timeIntervalSince(last.time) >= settingPauseSeconds,
               changesSetting(before: current, after: pool[index...]) { close() }
            guard let here = centre else { current = [sample]; centre = sample.coordinate; index += 1; continue }
            if inside(sample, here) {
                current.append(sample)
            } else if GeoMath.distance(here, sample.coordinate) <= noiseMeters,
                      let next = pool[(index + 1)...].first(where: { $0.firm && ($0.reader != sample.reader || $0.coordinate != sample.coordinate) }),
                      next.time.timeIntervalSince(sample.time) <= maximumGapSeconds, !cut(sample, next), inside(next, here) {
                // Away and straight back: noise of this stay, not a walk out and in again.
                current.append(sample)
            } else if let run = lookalikeRun(from: index, in: pool, centre: here, current: current, cut: cut, looksLikeStay: looksLikeStay) {
                // A jump of the position while the photos still show the stay's place, and back: its noise.
                current += run
                index += run.count
                continue
            } else {
                close(); current = [sample]; centre = sample.coordinate; index += 1; continue
            }
            // The centre follows the photos that agree; snapped ones never move it.
            centre = medoid(current.filter { $0.firm && inside($0, here) }).coordinate
            index += 1
        }
        close()
        // Each stay's centre is its own photos' alone: runs of stays side by side, joined in order. One run
        // of 32 stays or fewer is made on the calling thread.
        let part = max(32, found.count / (max(1, width) * 4) + 1)
        let result = ParallelWork.mapInOrder(Array(stride(from: 0, to: found.count, by: part)), width: width) { first in
            found[first..<min(first + part, found.count)].map { stay($0.members, owner: $0.owner) }
        }.flatMap { $0 }
        return result.sorted { $0.start == $1.start ? $0.photoIDs[0].uuidString < $1.photoIDs[0].uuidString : $0.start < $1.start }
    }

    /// Whether the photos read before a pause were taken on one side of a wall and those after it on the
    /// other: at least `settingPhotos` read photos on each side, `settingShare` of each agreeing, the two
    /// sides disagreeing. The photos after count until the next long pause.
    static func changesSetting(before: [Sample], after: ArraySlice<Sample>) -> Bool {
        func majority(_ settings: [Setting]) -> Setting? {
            guard settings.count >= settingPhotos else { return nil }
            let indoor = settings.filter { $0 == .indoor }.count
            if Double(indoor) >= settingShare * Double(settings.count) { return .indoor }
            if Double(settings.count - indoor) >= settingShare * Double(settings.count) { return .outdoor }
            return nil
        }
        var following: [Setting] = [], previous = after.first?.time
        for sample in after {
            guard let time = previous, sample.time.timeIntervalSince(time) <= maximumGapSeconds else { break }
            previous = sample.time
            if sample.firm, let setting = sample.setting { following.append(setting) }
            if following.count == 8 { break }
        }
        guard let earlier = majority(Array(before.compactMap { $0.firm ? $0.setting : nil }.suffix(8))), let later = majority(following) else { return false }
        return earlier != later
    }

    /// The photos from `index` on that are recorded off the stay (within `lookalikeMeters`) and each
    /// clearly show its place, when a photo back at the centre follows them within the stay's gaps and
    /// at most `lookalikeRun` photos later. Nil otherwise, or without `looksLikeStay`.
    static func lookalikeRun(from index: Int, in pool: [Sample], centre: GeoCoordinate, current: [Sample],
        cut: (Sample, Sample) -> Bool, looksLikeStay: ((UUID, [UUID]) -> Bool)?) -> [Sample]? {
        guard let looksLikeStay, let last = current.last else { return nil }
        let witnesses = current.filter { $0.firm && inside($0, centre) }.suffix(40).map(\.id)
        guard !witnesses.isEmpty else { return nil }
        var run: [Sample] = [], previous = current.last(where: \.firm) ?? last
        // Rough readings neither bring the photos back to the centre nor bridge a pause: they are passed over.
        for sample in pool[index...] where sample.firm {
            guard sample.time.timeIntervalSince(previous.time) <= maximumGapSeconds, !cut(previous, sample) else { return nil }
            if inside(sample, centre) { return run.isEmpty ? nil : run }
            guard run.count < lookalikeRun, GeoMath.distance(centre, sample.coordinate) <= lookalikeMeters,
                  looksLikeStay(sample.id, witnesses) else { return nil }
            run.append(sample); previous = sample
        }
        return nil
    }

    static func inside(_ sample: Sample, _ centre: GeoCoordinate) -> Bool {
        GeoMath.distance(centre, sample.coordinate) <= coreMeters + min(sample.accuracyMeters ?? 0, coreMeters)
    }

    /// The sample nearest the accuracy-weighted median of the samples' latitudes and longitudes.
    /// Readings one reader repeats at one spot weigh as one.
    static func medoid(_ samples: [Sample]) -> Sample {
        struct Key: Hashable { let reader: String; let latitude: Double; let longitude: Double }
        var weights: [Key: (sample: Sample, weight: Double)] = [:]
        for sample in samples {
            let key = Key(reader: sample.reader, latitude: sample.coordinate.latitude, longitude: sample.coordinate.longitude)
            // Each reading counts about once, a broad one less: the centre is where most photos agree,
            // not where the few sharpest fixes (often taken outside, on the way in or out) lie.
            let weight = min(1, 50 / max(sample.accuracyMeters ?? 50, 1))
            if let held = weights[key] { weights[key] = (held.sample, max(held.weight, weight)) } else { weights[key] = (sample, weight) }
        }
        let readings = weights.values.sorted { $0.sample.time == $1.sample.time ? $0.sample.id.uuidString < $1.sample.id.uuidString : $0.sample.time < $1.sample.time }
        func median(_ value: (Sample) -> Double) -> Double {
            let sorted = readings.sorted { value($0.sample) < value($1.sample) }
            let half = sorted.reduce(0) { $0 + $1.weight } / 2
            var total = 0.0
            for reading in sorted { total += reading.weight; if total >= half { return value(reading.sample) } }
            return value(sorted[sorted.count - 1].sample)
        }
        let latitude = median { $0.coordinate.latitude }, longitude = median { $0.coordinate.longitude }
        let middle = (try? GeoCoordinate(latitude: latitude, longitude: longitude)) ?? readings[0].sample.coordinate
        return readings.map(\.sample).min {
            let a = GeoMath.distance($0.coordinate, middle), b = GeoMath.distance($1.coordinate, middle)
            return a == b ? $0.id.uuidString < $1.id.uuidString : a < b
        }!
    }

    /// The centre of photos taken at one place, as a stay has it: the medoid of the photos that agree with
    /// one another (those within the core of a first medoid of them all), with how many agree. Shared with
    /// the owner's block edits (`BlockPlace`), so a photo given a block's place stands where the block does.
    public static func centre(of samples: [Sample]) -> (centre: Sample, agreeing: Int)? {
        guard !samples.isEmpty else { return nil }
        let members = samples.sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
        let first = medoid(members)
        let agreeing = members.filter { inside($0, first.coordinate) }
        return (medoid(agreeing.isEmpty ? members : agreeing), agreeing.count)
    }

    private static func stay(_ members: [Sample], owner: UUID?) -> Stay {
        // The centre of the photos that agree with one another: those within the core of a first centre.
        let firm = members.filter(\.firm)
        let centre = centre(of: firm.isEmpty ? members : firm)!.centre
        var snapped: [UUID: Double] = [:]
        for member in members {
            let meters = GeoMath.distance(centre.coordinate, member.coordinate)
            if meters > coreMeters { snapped[member.id] = meters }
        }
        return Stay(photoIDs: members.map(\.id), centre: centre.coordinate, centrePhotoID: centre.id,
            start: members[0].time, end: members[members.count - 1].time, snapped: snapped, ownerCellID: owner)
    }
}
