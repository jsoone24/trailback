#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

/// When and where a photo someone else sent was taken, read from the traveller's own photos.
///
/// A received photo has lost its capture time and position, but it is often a re-encoded copy of a
/// photo the traveller also has (sent back by a companion), or another view of a scene the traveller
/// photographed too. The visual feature of each photo (Apple Vision, on this Mac) finds those, and the
/// received photo borrows the time and place of the match:
/// - a near-identical image is the same photo: its time and position are taken as they are;
/// - a few close scenes, all from the same hours, give a time range and an area;
/// - photos received together keep the sender's order, so an unmatched one lies between the matched
///   photos received just before and after it.
/// A photo that kept a position says more: its GPS clock is the moment, or the hours the traveller
/// was at that spot are. And when the photos it resembles were taken at different hours of one stay,
/// the stay is still an answer: an interval within a day rather than a moment. Photos that resemble
/// it on several days say nothing, and the photo is left without a time.
/// The search only looks at the traveller's photos taken before the photo was sent (the file name or
/// date says when), and only within the trip. Every estimate says which rule made it, from which
/// photos and how close they were. It is an inferred value, never a recorded one.
public enum SharedPhotoRecovery {
    public static let method = "shared-photo-recovery-v1"

    /// One of the traveller's own photos with a trusted time.
    public struct Reference: Equatable, Sendable {
        public let id: UUID
        public let time: Date
        public let coordinate: GeoCoordinate?
        public init(id: UUID, time: Date, coordinate: GeoCoordinate?) { self.id = id; self.time = time; self.coordinate = coordinate }
    }

    /// A received photo to place.
    public struct Target: Equatable, Sendable {
        public let id: UUID
        public let detection: SharedPhotoDetection
        /// The photo's own time when it can be trusted (only its position is missing).
        public let knownTime: Date?
        /// A day read from a ticket or receipt in the photo, when there is one.
        public var dayHint: DateInterval?
        /// Not in the trip yet: received after it, so its own time lies outside. It joins the trip
        /// only on a clear match (`joins`).
        public let joinsTrip: Bool
        /// The position the photo kept although its time was lost, and its GPS clock (UTC) when it has one.
        public var fix: Fix?
        public init(id: UUID, detection: SharedPhotoDetection, knownTime: Date? = nil, dayHint: DateInterval? = nil, joinsTrip: Bool = false,
            fix: Fix? = nil) {
            self.id = id; self.detection = detection; self.knownTime = knownTime; self.dayHint = dayHint; self.joinsTrip = joinsTrip
            self.fix = fix
        }
    }

    public struct Fix: Equatable, Sendable {
        public let coordinate: GeoCoordinate
        public let gpsTime: Date?
        public init(coordinate: GeoCoordinate, gpsTime: Date?) { self.coordinate = coordinate; self.gpsTime = gpsTime }
    }

    /// Whether a thumbnail's upper third is dark (night, a dim room) or bright (daylight, a lit sky).
    /// Only opposite looks rule a candidate out; anything in between says nothing.
    public enum Light: Equatable, Sendable {
        case dark, bright
        public init?(upperLuminance: Double) {
            if upperLuminance < 0.16 { self = .dark } else if upperLuminance > 0.6 { self = .bright } else { return nil }
        }
    }

    /// Whether an estimate is clear enough to bring a photo the trip does not hold into it: the same
    /// image, or a close same scene. A place between matched photos received with it, or the local
    /// model's pick, only places a photo the trip already holds.
    public static func joins(_ estimate: Estimate) -> Bool {
        switch estimate.rule {
        case .sameImage: true
        case .sameScene: estimate.confidence >= 0.55
        case .batchOrder, .localModel, .gpsTime, .ownPlace, .sameStay: false
        }
    }

    public struct Estimate: Codable, Equatable, Sendable {
        public enum Rule: String, Codable, Sendable {
            /// A near-identical copy of one of the traveller's photos.
            case sameImage
            /// A few of the traveller's photos of the same scene, from the same hours.
            case sameScene
            /// Between the matched photos received just before and after it.
            case batchOrder
            /// The local vision model chose this place among the trip's own places of that time.
            case localModel
            /// The photo's own GPS clock (UTC), at a position the traveller could have been at then.
            case gpsTime
            /// The hours the traveller's own photos were taken at the position the photo kept.
            case ownPlace
            /// Photos it resembles from different hours of one stay: an interval within a day.
            case sameStay
        }
        public let rule: Rule
        public let time: Date
        public let earliest: Date
        public let latest: Date
        public let coordinate: GeoCoordinate?
        public let radiusMeters: Double?
        /// 0…1. How much the rule and the closeness of the match support the estimate.
        public let confidence: Double
        /// The traveller's photos (or matched received photos) the estimate comes from, closest first.
        public let witnessPhotoIDs: [UUID]
        /// Feature distances to the witnesses, in the same order (empty for rules that use none); for a
        /// copy found by its pixel hash, the share of the hash's 64 bits that differ.
        public let distances: [Double]
        public init(rule: Rule, time: Date, earliest: Date, latest: Date, coordinate: GeoCoordinate?, radiusMeters: Double?,
            confidence: Double, witnessPhotoIDs: [UUID], distances: [Double]) {
            self.rule = rule; self.time = time; self.earliest = earliest; self.latest = latest; self.coordinate = coordinate
            self.radiusMeters = radiusMeters; self.confidence = confidence; self.witnessPhotoIDs = witnessPhotoIDs; self.distances = distances
        }
    }

    /// Feature distances that count as the same image and the same scene. There is no published
    /// threshold and distances move between Vision revisions, so they are measured on the library:
    /// how close the traveller's own photos taken hours apart usually come to one another.
    public struct Thresholds: Equatable, Sendable {
        public let sameImage: Double
        public let sameScene: Double
        /// The typical nearest distance between photos of different hours; nil when there were too few.
        public let unrelated: Double?
        /// Revision 2 prints are unit vectors (distances 0…2); a re-encoded copy at the same size stays
        /// well under 0.2, while photos of different subjects are usually more than 0.5 apart.
        public static let fallback = Thresholds(sameImage: 0.12, sameScene: 0.35, unrelated: nil)
    }

    /// A place of the trip around the photo's time: the traveller's photos taken there together.
    public struct PlaceCandidate: Equatable, Sendable {
        public let representative: UUID
        public let photoIDs: [UUID]
        public let start: Date
        public let end: Date
        public let coordinate: GeoCoordinate?
        public let distance: Double
    }

    public struct Result: Equatable, Sendable {
        public let estimates: [UUID: Estimate]
        public let thresholds: Thresholds
    }

    /// The feature vectors of the traveller's photos, in time order, ready for nearest-photo searches.
    public struct Matcher: Sendable {
        let dimension: Int
        let references: [Reference]          // only those with a vector, in time order
        let matrix: [Float]                  // row-major, references.count × dimension
        let norms: [Float]
        /// The pixel hash of each reference row (0 when its picture is too plain to tell copies apart).
        let rowHashes: [UInt64]
        let trip: DateInterval
        public let thresholds: Thresholds

        public init(references: [Reference], vectors: [UUID: [Float]], hashes: [UUID: UInt64] = [:], trip: DateInterval) {
            let dimension = vectors.values.first?.count ?? 0
            let usable = references.filter { vectors[$0.id]?.count == dimension && dimension > 0 }
                .sorted { $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time < $1.time }
            var matrix = [Float](); matrix.reserveCapacity(usable.count * dimension)
            var norms = [Float](); norms.reserveCapacity(usable.count)
            for reference in usable {
                let vector = vectors[reference.id]!
                matrix += vector
                var squared: Float = 0
                vDSP_svesq(vector, 1, &squared, vDSP_Length(dimension))
                norms.append(squared)
            }
            self.dimension = dimension; self.references = usable; self.matrix = matrix; self.norms = norms; self.trip = trip
            self.rowHashes = usable.map { hashes[$0.id] ?? 0 }
            self.thresholds = Self.calibrate(references: usable, matrix: matrix, norms: norms, dimension: dimension)
        }

        /// Rows of the references taken inside `interval`.
        func rows(in interval: DateInterval) -> Range<Int> {
            func first(_ time: Date, after: Bool) -> Int {
                var low = 0, high = references.count
                while low < high {
                    let mid = (low + high) / 2
                    if after ? references[mid].time <= time : references[mid].time < time { low = mid + 1 } else { high = mid }
                }
                return low
            }
            let lower = first(interval.start, after: false), upper = first(interval.end, after: true)
            return lower..<max(lower, upper)
        }

        /// Euclidean feature distances from `vector` to every reference in `rows`.
        func distances(_ vector: [Float], rows: Range<Int>) -> [Float] {
            guard !rows.isEmpty, vector.count == dimension else { return [] }
            var dots = [Float](repeating: 0, count: rows.count)
            matrix.withUnsafeBufferPointer { m in
                vDSP_mmul(m.baseAddress! + rows.lowerBound * dimension, 1, vector, 1, &dots, 1,
                    vDSP_Length(rows.count), 1, vDSP_Length(dimension))
            }
            var own: Float = 0
            vDSP_svesq(vector, 1, &own, vDSP_Length(dimension))
            return dots.indices.map { index in (max(0, norms[rows.lowerBound + index] + own - 2 * dots[index])).squareRoot() }
        }

        /// Measured on the library: for photos spread across the trip, the nearest photo taken more
        /// than six hours apart. Its median is how close unrelated photos come; a same scene must be
        /// clearly closer, a same image much closer.
        static func calibrate(references: [Reference], matrix: [Float], norms: [Float], dimension: Int,
                              width: Int = RoutingTuning.workers) -> Thresholds {
            guard references.count >= 12, dimension > 0 else { return .fallback }
            let probe = Matcher(raw: references, matrix: matrix, norms: norms, dimension: dimension)
            let step = max(1, references.count / 300)
            /// The nearest photo of other hours to one probed row; nil when every photo is within six hours.
            func nearestApart(_ row: Int) -> Double? {
                let vector = Array(matrix[(row * dimension)..<((row + 1) * dimension)])
                let all = probe.distances(vector, rows: 0..<references.count)
                var best = Double.infinity
                for (other, value) in all.enumerated() where abs(references[other].time.timeIntervalSince(references[row].time)) > 6 * 3600 {
                    best = min(best, Double(value))
                }
                return best.isFinite ? best : nil
            }
            let probed = Array(stride(from: 0, to: references.count, by: step))
            var nearest: [Double]
            // Each probed row compares itself with every photo: rows in parts on all cores, put back in order.
            let parts = width > 1 ? Database.decodingParts(probed.count, perPart: 4) : [0..<probed.count]
            if parts.count > 1, let inParts = try? ParallelWork.orderedMap(parts, width: width, observesTask: false, { range in
                probed[range].compactMap(nearestApart)
            }) {
                nearest = Array(inParts.joined())
                if RoutingTuning.verifies {
                    precondition(nearest == probed.compactMap(nearestApart), "photo look thresholds measured in parallel differ")
                }
            } else {
                nearest = []
                for row in probed { if let best = nearestApart(row) { nearest.append(best) } }
            }
            guard nearest.count >= 8 else { return .fallback }
            nearest.sort()
            let median = nearest[nearest.count / 2]
            return Thresholds(sameImage: min(0.18, max(0.04, median * 0.3)), sameScene: min(0.55, max(0.12, median * 0.75)), unrelated: median)
        }

        private init(raw references: [Reference], matrix: [Float], norms: [Float], dimension: Int) {
            self.references = references; self.matrix = matrix; self.norms = norms; self.dimension = dimension
            self.rowHashes = []; self.trip = DateInterval(start: .distantPast, end: .distantFuture); self.thresholds = .fallback
        }

        /// Where to look for a target: inside the trip, at or before the moment it was sent, on the
        /// day a ticket in it names, or within two hours of its own time when that is trusted.
        public func window(for target: Target) -> DateInterval {
            if let known = target.knownTime {
                return DateInterval(start: max(trip.start, known.addingTimeInterval(-2 * 3600)), end: min(trip.end, known.addingTimeInterval(2 * 3600)))
            }
            var end = trip.end
            if let latest = target.detection.latestCapture, latest >= trip.start { end = min(end, latest) }
            var window = DateInterval(start: trip.start, end: max(trip.start, end))
            if let hint = target.dayHint {
                let widened = DateInterval(start: hint.start.addingTimeInterval(-3 * 3600), end: hint.end.addingTimeInterval(3 * 3600))
                if let both = window.intersection(with: widened) { window = both }
            }
            return window
        }

        /// The hours a question to the local model may offer places from: the day a ticket names, or
        /// the two days before the photo was sent (most photos are passed on the same or the next day).
        /// A photo sent days after the trip keeps the whole window, and so does one whose time a tool
        /// stamped: it was saved with others from any day of the trip.
        public func questionWindow(for target: Target) -> DateInterval {
            let window = window(for: target)
            guard !target.detection.reasons.contains(.placeholderTime), target.dayHint == nil, target.knownTime == nil, let latest = target.detection.latestCapture,
                  latest <= trip.end.addingTimeInterval(86_400), window.duration > 2 * 86_400 else { return window }
            return DateInterval(start: max(window.start, window.end.addingTimeInterval(-2 * 86_400)), end: window.end)
        }

        /// Differing bits between two pixel hashes that still make the same picture: resizing and
        /// recompression flip a few, another picture about half of the 64.
        public static let sameHashBits = 6

        /// A copy of one of the traveller's photos found by its pixel hash: robust to the resizing and
        /// recompression of messengers, where the visual feature can drift. Nil when no photo in the
        /// window has the same picture, when photos of other hours do too, or when the visual feature
        /// says the two are unrelated.
        func copy(_ target: Target, hash: UInt64, vector: [Float]?, window: DateInterval) -> Estimate? {
            guard hash != 0 else { return nil }
            let rows = rows(in: window)
            var hits: [(row: Int, bits: Int)] = []
            // A received photo with a trusted time is a reference too, but never its own match.
            for row in rows where rowHashes[row] != 0 && references[row].id != target.id {
                let bits = (rowHashes[row] ^ hash).nonzeroBitCount
                if bits <= Self.sameHashBits + 2 { hits.append((row, bits)) }
            }
            hits.sort { $0.bits == $1.bits ? $0.row < $1.row : $0.bits < $1.bits }
            guard let best = hits.first, best.bits <= Self.sameHashBits else { return nil }
            let anchor = references[best.row]
            let apart = { (row: Int) in abs(self.references[row].time.timeIntervalSince(anchor.time)) > 3 * 3600 }
            if hits.contains(where: { apart($0.row) && $0.bits <= best.bits + 2 }) { return nil }
            if let vector, let distance = distances(vector, rows: best.row..<(best.row + 1)).first,
               Double(distance) > (thresholds.unrelated ?? 0.6) { return nil }
            let close = hits.filter { !apart($0.row) && $0.bits <= Self.sameHashBits }
            return Estimate(rule: .sameImage, time: anchor.time, earliest: anchor.time, latest: anchor.time,
                coordinate: anchor.coordinate, radiusMeters: anchor.coordinate == nil ? nil : 50,
                confidence: min(0.95, 0.85 + 0.1 * (1 - Double(best.bits) / Double(Self.sameHashBits + 1))),
                witnessPhotoIDs: close.map { references[$0.row].id }, distances: close.map { Double($0.bits) / 64 })
        }

        /// The traveller's photo this one is a copy of, or the scene it shows, when the match is clear.
        /// Every photo of the window is compared: the closest photo from other hours (a rival) is
        /// found however many photos of the best hours come before it.
        func clearMatch(_ target: Target, vector: [Float], hash: UInt64? = nil) -> Estimate? {
            let window = window(for: target)
            if let hash, let copy = copy(target, hash: hash, vector: vector, window: window) { return copy }
            let rows = rows(in: window)
            let all = distances(vector, rows: rows)
            var bestRow = -1, bestDistance = Double.infinity
            for (offset, value) in all.enumerated() where references[rows.lowerBound + offset].id != target.id && Double(value) < bestDistance {
                bestRow = rows.lowerBound + offset; bestDistance = Double(value)
            }
            guard bestRow >= 0, bestDistance <= thresholds.sameScene else { return nil }
            let anchor = references[bestRow]
            // The closest from other hours: a generic view (a meal, a room) seen on several days does not say which one.
            var rival = Double.infinity
            var consistent: [(row: Int, distance: Double)] = []
            for (offset, value) in all.enumerated() {
                let row = rows.lowerBound + offset
                guard references[row].id != target.id else { continue }
                if abs(references[row].time.timeIntervalSince(anchor.time)) > 3 * 3600 { rival = min(rival, Double(value)) }
                else if Double(value) <= thresholds.sameScene { consistent.append((row, Double(value))) }
            }
            consistent.sort { $0.distance == $1.distance ? $0.row < $1.row : $0.distance < $1.distance }
            consistent = Array(consistent.prefix(8))
            if bestDistance <= thresholds.sameImage {
                if rival <= max(thresholds.sameImage, bestDistance * 1.5) { return nil }
                let close = consistent.filter { $0.distance <= max(thresholds.sameImage, bestDistance * 1.5) }
                let confidence = min(0.95, 0.85 + 0.1 * (1 - bestDistance / thresholds.sameImage))
                return Estimate(rule: .sameImage, time: anchor.time, earliest: anchor.time, latest: anchor.time,
                    coordinate: anchor.coordinate, radiusMeters: anchor.coordinate == nil ? nil : 50, confidence: confidence,
                    witnessPhotoIDs: close.map { references[$0.row].id }, distances: close.map(\.distance))
            }
            if rival <= bestDistance / 0.85 { return nil }
            let scene = consistent
            let times = scene.map { references[$0.row].time }.sorted()
            guard let earliest = times.first, let latest = times.last else { return nil }
            let time = times[times.count / 2]
            // An area only when the matched photos were taken close together.
            let located = scene.compactMap { references[$0.row].coordinate }
            var coordinate: GeoCoordinate?, radius: Double?
            if let first = located.first {
                let spread = located.map { GeoMath.distance(first, $0) }.max() ?? 0
                if spread <= 2_000 {
                    coordinate = located.min { a, b in
                        located.reduce(0) { $0 + GeoMath.distance(a, $1) } < located.reduce(0) { $0 + GeoMath.distance(b, $1) }
                    }
                    radius = max(150, spread)
                }
            }
            let confidence = 0.4 + 0.3 * max(0, 1 - bestDistance / thresholds.sameScene) + (scene.count >= 2 ? 0.05 : 0)
            return Estimate(rule: .sameScene, time: time, earliest: earliest, latest: latest, coordinate: coordinate, radiusMeters: radius,
                confidence: min(0.75, confidence), witnessPhotoIDs: scene.map { references[$0.row].id }, distances: scene.map(\.distance))
        }

        /// What places a target, strongest evidence first: its own GPS clock or position, a clear copy
        /// or same scene, then, for a photo whose time a tool stamped, the one stay every photo it
        /// resembles belongs to. Any other received photo with a rival from other hours stays
        /// unplaced, as before. `light` gives the look of a photo's upper third when it is known.
        public func match(_ target: Target, vector: [Float]?, hash: UInt64? = nil, light: (UUID) -> Light? = { _ in nil }) -> Estimate? {
            finish(target, prepareMatch(target, vector: vector, hash: hash), light: light)
        }

        /// A target's match as far as it goes without `light`: an estimate (or none) already, or the
        /// photos a stay would be made of. Reads only the matcher, so targets may be prepared on any thread.
        enum PreparedMatch { case done(Estimate?), stay([(row: Int, distance: Double)], copies: Bool) }

        func prepareMatch(_ target: Target, vector: [Float]?, hash: UInt64?) -> PreparedMatch {
            if let placed = fixEstimate(target) { return .done(placed) }
            guard let vector else { return .done(nil) }
            if let clear = clearMatch(target, vector: vector, hash: hash) { return .done(clear) }
            guard target.knownTime == nil, target.detection.reasons.contains(.placeholderTime) else { return .done(nil) }
            guard let (close, copies) = stayCandidates(target, vector: vector, hash: hash) else { return .done(nil) }
            return .stay(close, copies: copies)
        }

        /// The rest of a prepared match, asking `light` in the order `match` asked it.
        func finish(_ target: Target, _ prepared: PreparedMatch, light: (UUID) -> Light?) -> Estimate? {
            switch prepared {
            case .done(let estimate): estimate
            case .stay(let close, let copies): stay(target, close: close, copies: copies, light: light)
            }
        }

        /// The fastest anything carries a traveller (an airliner with a tail wind), in metres per second.
        static let reachableSpeed = 300.0
        /// How close the traveller's own photo must be to the position a photo kept to be at that spot.
        static let samePlaceMeters = 300.0
        /// The longest one stay's photos may lie apart and still name a day.
        static let stayHours = 24.0

        /// A photo that lost its time but kept a position. Its GPS clock is the moment when the trip's
        /// located photos just before and after could be reached from there; without a usable GPS
        /// clock, the hours the traveller's photos were taken at that spot are, when they fall within
        /// one stay.
        func fixEstimate(_ target: Target) -> Estimate? {
            guard target.knownTime == nil, let fix = target.fix else { return nil }
            let window = window(for: target)
            if let time = fix.gpsTime, window.contains(time) {
                let split = rows(in: DateInterval(start: trip.start, end: max(trip.start, time))).upperBound
                let before = references[..<split].last { $0.coordinate != nil }
                let after = references[split...].first { $0.coordinate != nil }
                let reachable = [before, after].compactMap { $0 }.allSatisfy { neighbour in
                    GeoMath.distance(neighbour.coordinate!, fix.coordinate) <= Self.reachableSpeed * max(60, abs(neighbour.time.timeIntervalSince(time))) + 1_000
                }
                if reachable {
                    return Estimate(rule: .gpsTime, time: time, earliest: time, latest: time, coordinate: fix.coordinate, radiusMeters: 50,
                        confidence: before == nil && after == nil ? 0.6 : 0.9, witnessPhotoIDs: [before, after].compactMap { $0?.id }, distances: [])
                }
            }
            let rows = rows(in: window)
            let there = rows.filter { row in
                references[row].id != target.id && references[row].coordinate.map { GeoMath.distance($0, fix.coordinate) <= Self.samePlaceMeters } == true
            }
            guard let first = there.first, let last = there.last,
                  references[last].time.timeIntervalSince(references[first].time) <= Self.stayHours * 3600 else { return nil }
            let nearest = there.min { GeoMath.distance(references[$0].coordinate!, fix.coordinate) < GeoMath.distance(references[$1].coordinate!, fix.coordinate) }!
            let hours = references[last].time.timeIntervalSince(references[first].time) / 3600
            return Estimate(rule: .ownPlace, time: references[nearest].time, earliest: references[first].time, latest: references[last].time,
                coordinate: fix.coordinate, radiusMeters: Self.samePlaceMeters, confidence: hours <= 3 ? 0.6 : 0.45,
                witnessPhotoIDs: there.prefix(8).map { references[$0].id }, distances: [])
        }

        /// Every photo the target resembles as closely as its best match (the photos that keep a
        /// clear match from being one), less those whose look is the opposite of the target's (a
        /// night view against a daylight one). When what is left was taken within one stay (a day at
        /// most) it places the target in that interval, at the place when they were taken together.
        /// Nil when they spread over more than a day.
        func stay(_ target: Target, vector: [Float], hash: UInt64?, light: (UUID) -> Light?) -> Estimate? {
            guard let (close, copies) = stayCandidates(target, vector: vector, hash: hash) else { return nil }
            return stay(target, close: close, copies: copies, light: light)
        }

        /// The photos a stay is made of, before their look is asked: those sharing the target's
        /// picture (`copies`), else those looking as close as its best match. Nil when nothing looks close.
        func stayCandidates(_ target: Target, vector: [Float], hash: UInt64?) -> (close: [(row: Int, distance: Double)], copies: Bool)? {
            let rows = rows(in: window(for: target))
            var close: [(row: Int, distance: Double)] = []
            var copies = false
            if let hash, hash != 0 {
                let hits = rows.filter { rowHashes[$0] != 0 && references[$0].id != target.id }
                    .map { (row: $0, bits: (rowHashes[$0] ^ hash).nonzeroBitCount) }
                // As for a clear copy: a hash that agrees while the visual feature says unrelated is a coincidence.
                if let best = hits.min(by: { $0.bits < $1.bits }), best.bits <= Self.sameHashBits,
                   distances(vector, rows: best.row..<(best.row + 1)).first.map({ Double($0) <= (thresholds.unrelated ?? 0.6) }) ?? true {
                    close = hits.filter { $0.bits <= best.bits + 2 }.map { ($0.row, Double($0.bits) / 64) }
                    copies = true
                }
            }
            if close.isEmpty {
                let all = distances(vector, rows: rows)
                var best = Double.infinity
                for (offset, value) in all.enumerated() where references[rows.lowerBound + offset].id != target.id { best = min(best, Double(value)) }
                guard best <= thresholds.sameScene else { return nil }
                let limit = best <= thresholds.sameImage ? max(thresholds.sameImage, best * 1.5) : min(thresholds.sameScene, best / 0.85)
                for (offset, value) in all.enumerated() where Double(value) <= limit && references[rows.lowerBound + offset].id != target.id {
                    close.append((rows.lowerBound + offset, Double(value)))
                }
            }
            return (close, copies)
        }

        func stay(_ target: Target, close: [(row: Int, distance: Double)], copies: Bool, light: (UUID) -> Light?) -> Estimate? {
            var close = close
            if let own = light(target.id) {
                let kept = close.filter { light(references[$0.row].id).map { $0 == own } ?? true }
                if !kept.isEmpty { close = kept }
            }
            close.sort { $0.distance == $1.distance ? $0.row < $1.row : $0.distance < $1.distance }
            guard let best = close.first else { return nil }
            let times = close.map { references[$0.row].time }
            guard let earliest = times.min(), let latest = times.max(), latest.timeIntervalSince(earliest) <= Self.stayHours * 3600 else { return nil }
            let located = close.compactMap { references[$0.row].coordinate }
            var coordinate: GeoCoordinate?, radius: Double?
            if let first = located.first {
                let spread = located.map { GeoMath.distance(first, $0) }.max() ?? 0
                if spread <= 2_000 {
                    coordinate = located.min { a, b in
                        located.reduce(0) { $0 + GeoMath.distance(a, $1) } < located.reduce(0) { $0 + GeoMath.distance(b, $1) }
                    }
                    radius = max(150, spread)
                }
            }
            let closeness = copies ? 1 - best.distance * 64 / Double(Self.sameHashBits + 1) : max(0, 1 - best.distance / thresholds.sameScene)
            return Estimate(rule: .sameStay, time: references[best.row].time, earliest: earliest, latest: latest, coordinate: coordinate,
                radiusMeters: radius, confidence: min(0.5, 0.3 + 0.2 * closeness), witnessPhotoIDs: close.prefix(8).map { references[$0.row].id },
                distances: close.prefix(8).map(\.distance))
        }

        /// The trip's places around the target's time, nearest-looking first: the traveller's photos in
        /// the window, grouped where they were taken within 45 minutes and 1.5 km of one another.
        public func placeCandidates(for target: Target, vector: [Float], limit: Int = 3) -> [PlaceCandidate] {
            let rows = rows(in: questionWindow(for: target))
            guard !rows.isEmpty else { return [] }
            let all = distances(vector, rows: rows)
            var groups: [[Int]] = []
            for row in rows where references[row].id != target.id {
                if let last = groups.last?.last {
                    let a = references[last], b = references[row]
                    let apart = a.coordinate.flatMap { x in b.coordinate.map { GeoMath.distance(x, $0) } } ?? 0
                    if b.time.timeIntervalSince(a.time) <= 45 * 60, apart <= 1_500 { groups[groups.count - 1].append(row); continue }
                }
                groups.append([row])
            }
            let candidates = groups.map { group -> PlaceCandidate in
                let best = group.min { all[$0 - rows.lowerBound] < all[$1 - rows.lowerBound] }!
                return PlaceCandidate(representative: references[best].id, photoIDs: group.map { references[$0].id },
                    start: references[group[0]].time, end: references[group[group.count - 1]].time,
                    coordinate: references[best].coordinate ?? group.lazy.compactMap { self.references[$0].coordinate }.first,
                    distance: Double(all[best - rows.lowerBound]))
            }
            return Array(candidates.sorted { $0.distance == $1.distance ? $0.start < $1.start : $0.distance < $1.distance }.prefix(limit))
        }
    }

    /// Feature matches first, then the order of photos received together.
    public static func recover(targets: [Target], vectors: [UUID: [Float]], hashes: [UUID: UInt64] = [:], references: [Reference],
        trip: DateInterval, light: (UUID) -> Light? = { _ in nil }) -> Result {
        recover(targets: targets, vectors: vectors, hashes: hashes,
            matcher: Matcher(references: references, vectors: vectors, hashes: hashes, trip: trip), light: light)
    }

    /// `extra` are estimates found another way (the local model), used as batch anchors as well.
    public static func recover(targets: [Target], vectors: [UUID: [Float]], hashes: [UUID: UInt64] = [:], matcher: Matcher,
        extra: [UUID: Estimate] = [:], light: (UUID) -> Light? = { _ in nil }) -> Result {
        var estimates = matched(targets: targets, vectors: vectors, hashes: hashes, matcher: matcher, extra: extra, light: light)
        for (id, estimate) in batchEstimates(targets: targets, anchored: estimates, trip: matcher.trip) where estimates[id] == nil {
            estimates[id] = estimate
        }
        return Result(estimates: estimates, thresholds: matcher.thresholds)
    }

    /// `extra` with each target's own match over it, in target order.
    static func matched(targets: [Target], vectors: [UUID: [Float]], hashes: [UUID: UInt64], matcher: Matcher,
                        extra: [UUID: Estimate], light: (UUID) -> Light?, width: Int = RoutingTuning.workers) -> [UUID: Estimate] {
        func inTurn() -> [UUID: Estimate] {
            var plain = extra
            for target in targets {
                guard let estimate = matcher.match(target, vector: vectors[target.id], hash: hashes[target.id], light: light) else { continue }
                plain[target.id] = estimate
            }
            return plain
        }
        let parts = width > 1 ? Database.decodingParts(targets.count, perPart: 4) : []
        guard parts.count > 1 else { return inTurn() }
        /// Each target compared with the trip's photos on all cores; what is left (the look of a stay's
        /// photos, read from their thumbnails once each) asked here, target by target, as before.
        func inParts() -> [UUID: Estimate]? {
            guard let prepared = try? ParallelWork.orderedMap(parts, width: width, observesTask: false, { range in
                targets[range].map { matcher.prepareMatch($0, vector: vectors[$0.id], hash: hashes[$0.id]) }
            }).flatMap({ $0 }) else { return nil }
            var estimates = extra
            for (target, prepared) in zip(targets, prepared) {
                guard let estimate = matcher.finish(target, prepared, light: light) else { continue }
                estimates[target.id] = estimate
            }
            return estimates
        }
        guard let estimates = inParts() else { return inTurn() }
        if RoutingTuning.verifies {
            // A thumbnail's look may change between two reads: compared the tolerant way.
            RoutingTuning.expectAgreement(estimates, parallel: inParts, plain: inTurn, "received photos matched in parallel differ")
        }
        return estimates
    }

    /// Photos received together, in the order they arrived: same messenger, named within three
    /// minutes of one another. Only a messenger's file name keeps that order (its sequence); photos
    /// without one are never grouped, since their file dates are the order they were copied in.
    static func batches(_ targets: [Target]) -> [[Target]] {
        let ordered = targets.filter { target in
            guard let channel = target.detection.channel, channel != .screenshot else { return false }
            return target.detection.sequence != nil && target.knownTime == nil
        }.sorted { a, b in
            let x = a.detection, y = b.detection
            if x.channel != y.channel { return (x.channel?.rawValue ?? "") < (y.channel?.rawValue ?? "") }
            if x.sequence != y.sequence { return x.sequence! < y.sequence! }
            return a.id.uuidString < b.id.uuidString
        }
        var result: [[Target]] = []
        for target in ordered {
            if let last = result.last?.last, last.detection.channel == target.detection.channel,
               let a = last.detection.sequence, let b = target.detection.sequence, b - a <= 180 {
                result[result.count - 1].append(target)
            } else { result.append([target]) }
        }
        return result
    }

    /// An unmatched photo between two matched ones of its batch, whose times keep the batch order and
    /// lie within six hours, is placed between them in proportion to its position. Its position is
    /// left to the photos around that moment.
    static func batchEstimates(targets: [Target], anchored: [UUID: Estimate], trip: DateInterval) -> [UUID: Estimate] {
        var result: [UUID: Estimate] = [:]
        for batch in batches(targets) where batch.count >= 3 {
            let anchors = batch.indices.filter { anchored[batch[$0].id] != nil }
            for (left, right) in zip(anchors, anchors.dropFirst()) where right - left >= 2 {
                guard let a = anchored[batch[left].id], let b = anchored[batch[right].id],
                      b.time >= a.time, b.time.timeIntervalSince(a.time) <= 6 * 3600 else { continue }
                for index in (left + 1)..<right where anchored[batch[index].id] == nil {
                    let fraction = Double(index - left) / Double(right - left)
                    let time = a.time.addingTimeInterval(b.time.timeIntervalSince(a.time) * fraction)
                    guard trip.contains(time), batch[index].detection.latestCapture.map({ time <= $0 }) ?? true else { continue }
                    result[batch[index].id] = Estimate(rule: .batchOrder, time: time, earliest: a.time, latest: b.time, coordinate: nil,
                        radiusMeters: nil, confidence: 0.3, witnessPhotoIDs: [batch[left].id, batch[right].id], distances: [])
                }
            }
        }
        return result
    }

    /// The place the local vision model chose among `candidates`, as an estimate: the moment of the
    /// candidate's closest-looking photo, within the hours the traveller was there.
    public static func modelEstimate(_ candidate: PlaceCandidate, confidence: Double, matcher: Matcher) -> Estimate? {
        guard let representative = matcher.references.first(where: { $0.id == candidate.representative }) else { return nil }
        return Estimate(rule: .localModel, time: representative.time, earliest: candidate.start, latest: candidate.end,
            coordinate: candidate.coordinate, radiusMeters: candidate.coordinate == nil ? nil : 1_500,
            confidence: min(0.5, 0.2 + 0.3 * max(0, min(1, confidence))), witnessPhotoIDs: [candidate.representative], distances: [candidate.distance])
    }

    /// Days a ticket, receipt or sign in the photo names, from its recognised text: 2030.01.15,
    /// 2030-01-15, 2030/1/15, 2030년 1월 15일, 15 Jan 2030 or Jan 15, 2030. Only days in `trip` are kept,
    /// read in `zone`.
    public static func ticketDays(in lines: [String], trip: DateInterval, zone: TimeZone) -> [DateInterval] {
        let text = lines.joined(separator: "\n")
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        var found: [(Int, Int, Int)] = []
        func scan(_ pattern: String, _ read: ([String]) -> (Int, Int, Int)?) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let groups = (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
                if let date = read(groups) { found.append(date) }
            }
        }
        scan(#"(?<!\d)(20\d{2}|19\d{2})\s?[./-]\s?(\d{1,2})\s?[./-]\s?(\d{1,2})(?!\d)"#) { g in (Int(g[1])!, Int(g[2])!, Int(g[3])!) }
        scan(#"(20\d{2}|19\d{2})\s?년\s?(\d{1,2})\s?월\s?(\d{1,2})\s?일"#) { g in (Int(g[1])!, Int(g[2])!, Int(g[3])!) }
        scan(#"(?<!\d)(\d{1,2})\s?([A-Za-z]{3})[a-z]*\.?,?\s?((?:19|20)\d{2})(?!\d)"#) { g in
            months.firstIndex(of: g[2].lowercased()).map { (Int(g[3])!, $0 + 1, Int(g[1])!) }
        }
        scan(#"(?<![A-Za-z])([A-Za-z]{3})[a-z]*\.?\s(\d{1,2}),?\s((?:19|20)\d{2})(?!\d)"#) { g in
            months.firstIndex(of: g[1].lowercased()).map { (Int(g[3])!, $0 + 1, Int(g[2])!) }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var days: [DateInterval] = []
        for (year, month, day) in found where (1...12).contains(month) && (1...31).contains(day) {
            guard let start = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                  calendar.component(.day, from: start) == day,
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else { continue }
            let interval = DateInterval(start: start, end: end)
            guard interval.intersects(trip), !days.contains(interval) else { continue }
            days.append(interval)
        }
        return days.sorted { $0.start < $1.start }
    }
}
