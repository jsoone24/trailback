#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

/// Whether photos were taken at the same place, from what they show: the room, the building, the
/// spot. The main signal is the visual feature each photo's thumbnail has on this Mac
/// (`SharedPhotoFeatureStore`): cheap, deterministic, and the same answer every time. Only a pair the
/// feature cannot settle (between `Thresholds.same` and `Thresholds.different`) may carry an answer
/// the local model gave about that pair (`Reading`). The model adds evidence, never a clear verdict on
/// its own: it never moves a photo or draws a line itself. Pure: nothing here reads or writes the library.
public enum PhotoSamePlace {
    public enum Answer: String, Codable, Sendable { case same, different, unsure }

    /// One photo as compared here: its visual feature and pixel hash when known.
    public struct Photo: Equatable, Sendable {
        public let id: UUID
        public let vector: [Float]?
        /// 64-bit difference hash; nil or 0 when the picture is too plain for one.
        public let hash: UInt64?
        public init(id: UUID, vector: [Float]?, hash: UInt64? = nil) { self.id = id; self.vector = vector; self.hash = hash }
    }

    public struct Evidence: Equatable, Sendable {
        public enum Source: Equatable, Sendable {
            /// Nothing to compare (no feature on one side).
            case none
            /// The visual feature distance.
            case featurePrint
            /// The same picture (pixel hashes a few bits apart).
            case pixelHash
            /// The local model's answer about the pair, for a pair the feature left unsure.
            case localModel(String)
        }
        public let source: Source
        /// The feature distance to the closest photo compared (0…2 for revision-2 prints).
        public let distance: Double?
        /// The photos compared that look like the same place.
        public let witnessIDs: [UUID]
        public init(source: Source, distance: Double?, witnessIDs: [UUID] = []) {
            self.source = source; self.distance = distance; self.witnessIDs = witnessIDs
        }
    }

    public struct Verdict: Equatable, Sendable {
        public let answer: Answer
        /// 0…1. For a feature verdict it grows with how far the distance lies past the threshold; for a
        /// model verdict it is the model's own, never above `Reading.maximumConfidence`.
        public let confidence: Double
        public let evidence: Evidence
        /// Clear enough for a rule to act on it (move a stray, keep a photo in its stay).
        public var isClearlySame: Bool { answer == .same && confidence >= PhotoSamePlace.actionConfidence }
        public var isClearlyDifferent: Bool { answer == .different && confidence >= PhotoSamePlace.actionConfidence }
    }

    /// What a rule needs before acting on a verdict.
    public static let actionConfidence = 0.7

    /// Feature distances (Euclidean, revision-2 prints) at or under `same` are the same place; at or
    /// over `different`, another place; in between the feature cannot tell. The nearest photo of the
    /// same stay and the nearest photo of another stay lie close together in distance: the feature
    /// mostly sees what kind of scene a photo is, so only a close match counts, and only with two
    /// witnesses.
    public struct Thresholds: Equatable, Sendable {
        public let same: Double
        public let different: Double
        public init(same: Double, different: Double) { self.same = same; self.different = max(same, different) }
        public static let standard = Thresholds(same: 0.40, different: 0.90)
    }

    /// The farthest feature distance a same picture by pixel hash may have (`SharedPhotoRecovery`'s
    /// "unrelated" median on this library is about 0.6).
    public static let hashFeatureLimit = 0.6

    /// Pixel hashes this many bits apart or fewer are the same picture (`SharedPhotoRecovery.Matcher.sameHashBits`).
    public static let sameHashBits = SharedPhotoRecovery.Matcher.sameHashBits

    /// The local model's answer about one pair of photos, as kept (`LibrarySession.recordSamePlaceReading`).
    public struct Reading: Codable, Equatable, Sendable {
        public let photoIDs: [UUID]
        public let answer: Answer
        public let confidence: Double
        public let model: String
        /// Never above this, which is under `actionConfidence`: a model answer alone is never clear
        /// enough for a rule to act on (`blockConsensus` lets it be a second witness only).
        public static let maximumConfidence = 0.65
        public init(photoIDs: [UUID], answer: Answer, confidence: Double, model: String) {
            self.photoIDs = photoIDs; self.answer = answer; self.confidence = confidence; self.model = model
        }
    }

    /// The pair key a model reading is kept under: the two ids in a fixed order.
    public static func pairKey(_ a: UUID, _ b: UUID) -> String {
        a.uuidString < b.uuidString ? "\(a.uuidString)|\(b.uuidString)" : "\(b.uuidString)|\(a.uuidString)"
    }

    /// Euclidean distance between two features of the same length; nil otherwise.
    static func distance(_ a: [Float], _ b: [Float]) -> Double? {
        guard a.count == b.count, !a.isEmpty else { return nil }
        var value: Float = 0
        vDSP_distancesq(a, 1, b, 1, &value, vDSP_Length(a.count))
        let root = Double(value).squareRoot()
        #if canImport(Vision)
        return root.isFinite ? root : nil
        #else
        // Off the Mac the vectors come from another model; put its distance on Vision's scale.
        let scaled = PhotoFeatureEngines.current.map { $0.visionScaleDistance(root) } ?? root
        return scaled.isFinite ? scaled : nil
        #endif
    }

    static func sameHash(_ a: UInt64?, _ b: UInt64?) -> Bool {
        guard let a, let b, a != 0, b != 0 else { return false }
        return (a ^ b).nonzeroBitCount <= sameHashBits
    }

    /// Whether `a` and `b` were taken at the same place. `readings` are the model's answers by
    /// `pairKey`; one is used only when the feature leaves the pair unsure.
    public static func samePlace(_ a: Photo, _ b: Photo, thresholds: Thresholds = .standard,
        readings: [String: Reading] = [:]) -> Verdict {
        guard let va = a.vector, let vb = b.vector, let d = distance(va, vb) else {
            return model(readings[pairKey(a.id, b.id)], distance: nil, witness: b.id) ?? Verdict(answer: .unsure, confidence: 0,
                evidence: Evidence(source: .none, distance: nil))
        }
        // A hash that agrees while the feature says the pictures differ in more than detail is a coincidence.
        if sameHash(a.hash, b.hash), d < hashFeatureLimit {
            return Verdict(answer: .same, confidence: 0.95, evidence: Evidence(source: .pixelHash, distance: d, witnessIDs: [b.id]))
        }
        if d <= thresholds.same {
            return Verdict(answer: .same, confidence: sameConfidence(d, thresholds),
                evidence: Evidence(source: .featurePrint, distance: d, witnessIDs: [b.id]))
        }
        if d >= thresholds.different {
            return Verdict(answer: .different, confidence: differentConfidence(d, thresholds),
                evidence: Evidence(source: .featurePrint, distance: d))
        }
        return model(readings[pairKey(a.id, b.id)], distance: d, witness: b.id)
            ?? Verdict(answer: .unsure, confidence: 0.5, evidence: Evidence(source: .featurePrint, distance: d))
    }

    /// 0.7 at the threshold, up to 0.95 for an identical feature.
    static func sameConfidence(_ d: Double, _ t: Thresholds) -> Double { 0.7 + 0.25 * max(0, 1 - d / max(t.same, 1e-6)) }
    static func differentConfidence(_ d: Double, _ t: Thresholds) -> Double {
        0.7 + 0.25 * min(1, max(0, d - t.different) / max(t.different, 1e-6))
    }

    static func model(_ reading: Reading?, distance: Double?, witness: UUID) -> Verdict? {
        guard let reading, reading.answer != .unsure, reading.confidence.isFinite, reading.confidence >= actionConfidence else { return nil }
        return Verdict(answer: reading.answer, confidence: min(Reading.maximumConfidence, reading.confidence),
            evidence: Evidence(source: .localModel(reading.model), distance: distance, witnessIDs: reading.answer == .same ? [witness] : []))
    }

    /// Which photos of a block show its place.
    public struct Consensus: Equatable, Sendable {
        /// The photos taken at the block's place: the given anchors, or the largest group of photos
        /// that look alike, in the order given.
        public let majority: [UUID]
        /// Every other photo (with a feature or not) against the majority.
        public let verdicts: [UUID: Verdict]
        /// For each photo one feature witness short of the same place: the closest majority photo the
        /// feature left open, the pair whose model answer could settle it (`blockConsensus`).
        public let borderline: [UUID: UUID]
    }

    /// A block's photos against its place. `anchors`, when given, are the photos known to be at the
    /// place (their positions agree); otherwise the majority is the largest group of photos linked by
    /// clear same-place pairs, and nil when none has two members. A photo is the same place when at
    /// least two majority photos look like it (one when the majority has fewer than three), and
    /// another place when every majority photo looks unlike it.
    ///
    /// The local model is never a witness on its own: a "same" answer about the closest open pair
    /// counts only as the second witness of a photo one majority photo already clearly matches by
    /// feature, and only while clear "different" features do not outnumber the witnesses. Asked
    /// whether two photos are of one place, the model said yes to a pair of places kilometres apart.
    public static func blockConsensus(_ photos: [Photo], anchors: Set<UUID>? = nil, thresholds: Thresholds = .standard,
        readings: [String: Reading] = [:]) -> Consensus {
        let majority: [Photo]
        if let anchors { majority = photos.filter { anchors.contains($0.id) && $0.vector != nil } }
        else { majority = largestGroup(photos, thresholds: thresholds) }
        let majorityIDs = Set(majority.map(\.id))
        var verdicts: [UUID: Verdict] = [:], borderline: [UUID: UUID] = [:]
        let needed = majority.count >= 3 ? 2 : 1
        for photo in photos where !majorityIDs.contains(photo.id) {
            guard !majority.isEmpty else {
                verdicts[photo.id] = Verdict(answer: .unsure, confidence: 0, evidence: Evidence(source: .none, distance: nil)); continue
            }
            // By feature or hash only.
            let pairs = majority.map { (other: $0, verdict: samePlace(photo, $0, thresholds: thresholds)) }
            let nearest = pairs.compactMap { pair in pair.verdict.evidence.distance }.min()
            let byFeature = pairs.filter { $0.verdict.answer == .same }
                .sorted { ($0.verdict.evidence.distance ?? 2) < ($1.verdict.evidence.distance ?? 2) }
            let unlike = pairs.filter { $0.verdict.isClearlyDifferent }.count
            // The closest pair the feature left open: the one worth asking the model about.
            let open = pairs.filter { $0.verdict.answer == .unsure && $0.verdict.evidence.distance != nil }
                .min { $0.verdict.evidence.distance! < $1.verdict.evidence.distance! }
            // Whether a model "same" about `open` would make the photo the same place.
            let modelCanTip = open != nil && !byFeature.isEmpty && byFeature.count + 1 >= needed && unlike <= byFeature.count + 1
            if byFeature.count >= needed || byFeature.contains(where: { $0.verdict.evidence.source == .pixelHash }) {
                let best = byFeature[0].verdict
                let extra = byFeature.count >= 3 ? 0.03 : 0
                verdicts[photo.id] = Verdict(answer: .same, confidence: min(0.97, best.confidence + extra),
                    evidence: Evidence(source: best.evidence.source, distance: best.evidence.distance, witnessIDs: byFeature.map(\.other.id)))
            } else if pairs.allSatisfy({ $0.verdict.answer == .different }) {
                verdicts[photo.id] = pairs.min { ($0.verdict.evidence.distance ?? 2) < ($1.verdict.evidence.distance ?? 2) }!.verdict
            } else if let open, let decided = model(readings[pairKey(photo.id, open.other.id)], distance: open.verdict.evidence.distance,
                          witness: open.other.id) {
                if decided.answer == .same, modelCanTip {
                    // One clear feature witness and the model's answer about the next closest photo.
                    let best = byFeature[0].verdict
                    verdicts[photo.id] = Verdict(answer: .same, confidence: best.confidence,
                        evidence: Evidence(source: decided.evidence.source, distance: best.evidence.distance,
                            witnessIDs: byFeature.map(\.other.id) + [open.other.id]))
                } else {
                    // Evidence only: never clear enough to act on (`Reading.maximumConfidence`).
                    verdicts[photo.id] = decided
                }
            } else {
                verdicts[photo.id] = Verdict(answer: .unsure, confidence: 0.5,
                    evidence: Evidence(source: nearest == nil ? .none : .featurePrint, distance: nearest,
                        witnessIDs: byFeature.map(\.other.id)))
                if modelCanTip, let open { borderline[photo.id] = open.other.id }
            }
        }
        return Consensus(majority: photos.filter { majorityIDs.contains($0.id) }.map(\.id), verdicts: verdicts, borderline: borderline)
    }

    /// The photos of `block` whose GPS position strays from the block's place (`strays`) but whose
    /// content clearly shows it: the hook a block's place rule uses to move such a photo with
    /// confidence. The block's other photos with a feature are the place's witnesses. Only clear
    /// verdicts are returned; a stray the feature and the model leave open is not.
    public static func confirmedStrays(_ block: [Photo], strays: Set<UUID>, thresholds: Thresholds = .standard,
        readings: [String: Reading] = [:]) -> [UUID: Verdict] {
        let anchors = Set(block.map(\.id)).subtracting(strays)
        guard !strays.isEmpty, !anchors.isEmpty else { return [:] }
        let consensus = blockConsensus(block, anchors: anchors, thresholds: thresholds, readings: readings)
        return consensus.verdicts.filter { strays.contains($0.key) && $0.value.isClearlySame }
    }

    /// The largest group of photos linked by clear same-place pairs (`samePlace` by feature or hash);
    /// empty when no group has two members. Ties go to the group whose first photo comes first. A very
    /// large block is judged on an even sample, so the work stays small.
    static func largestGroup(_ photos: [Photo], thresholds: Thresholds) -> [Photo] {
        let usable = photos.filter { $0.vector != nil }
        let step = max(1, usable.count / 200)
        let sample = stride(from: 0, to: usable.count, by: step).map { usable[$0] }
        var parent = Array(sample.indices)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        for i in sample.indices {
            for j in sample.indices where j > i {
                let verdict = samePlace(sample[i], sample[j], thresholds: thresholds)
                if verdict.answer == .same { let a = root(i), b = root(j); if a != b { parent[max(a, b)] = min(a, b) } }
            }
        }
        var groups: [Int: [Int]] = [:]
        for i in sample.indices { groups[root(i), default: []].append(i) }
        guard let best = groups.values.max(by: { $0.count == $1.count ? $0[0] > $1[0] : $0.count < $1.count }), best.count >= 2 else { return [] }
        return best.map { sample[$0] }
    }
}
