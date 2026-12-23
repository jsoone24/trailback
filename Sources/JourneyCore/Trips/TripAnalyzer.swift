import Foundation
import Crypto

/// Conservative sample clustering. No transport-network geometry is manufactured here.
public enum TripAnalyzer {
    public static let algorithm = "sample-stays-and-mode-alternatives-v2"
    public static let photoPlaceAlgorithm = "sample-photo-place-boundaries-v1"
    public static let photoTrackAlgorithm = "sample-photo-track-constraints-v1"
    public static let reviewedPhotoAlgorithm = "sample-reviewed-photo-locations-v1"
    public static let photoCorrectionContextAlgorithm = "sample-photo-correction-context-v1"
    public static let maximumRouteAnchorUncertaintyMeters = 200.0
    private static let maximumAccuracy = maximumRouteAnchorUncertaintyMeters
    static func isUncertainPhotoCorrection(_ point: TrackObservation) -> Bool {
        (point.origin == .humanPhotoPlace || point.origin == .reviewedPhotoLocation || point.origin == .automaticPhotoPlace)
            && (point.accuracyMeters ?? 0) > maximumAccuracy
    }
    private static func analysisAlgorithm(_ points: [TrackObservation], photos:[TripPhotoMoment]) -> String {
        if points.contains(where:{ $0.origin == .reviewedPhotoLocation }) { return reviewedPhotoAlgorithm }
        // Older analyses could show corrected photo moments while still routing on EXIF.
        // Already represented human pins retain their existing algorithm and signatures.
        if points.contains(where:{ $0.origin.isPhotoEvidence }) {
            if photos.contains(where:{ $0.locationBasis == .reviewedEstimate }) { return photoCorrectionContextAlgorithm }
            let human = photos.filter { $0.locationBasis == .humanAnchor && $0.manualAnchor?.coordinate != nil && $0.time != nil }
            if !human.isEmpty {
                struct Position: Hashable { let time:Date; let latitude:Double; let longitude:Double }
                let represented = Set(points.filter { $0.origin == .humanPhotoPlace }.map {
                    Position(time:$0.timestamp,latitude:$0.coordinate.latitude,longitude:$0.coordinate.longitude)
                })
                if human.contains(where:{ photo in
                    guard let time = photo.time, let coordinate = photo.manualAnchor?.coordinate else { return false }
                    return !represented.contains(Position(time:time,latitude:coordinate.latitude,longitude:coordinate.longitude))
                }) { return photoCorrectionContextAlgorithm }
            }
        }
        if points.contains(where: { $0.origin.isPhotoEvidence }) && points.contains(where: { $0.origin.isTrackEvidence }) { return photoTrackAlgorithm }
        return points.contains { $0.origin == .humanPhotoPlace } ? photoPlaceAlgorithm : algorithm
    }
    private static let maximumGap = 600.0
    /// The rules below that decide chains, apart from the inputs. An analysis made by older rules is
    /// made again when the owner recalculates the trip, though its inputs did not change.
    public static let ruleVersion = 3
    /// Positions in time order; those of one instant by where they were read (`sourcePath`, the photo or
    /// the line of the file), so that one same set of evidence always makes the same chains. A point's id
    /// is drawn from its source's digest, which changes with every byte of that source, even one that
    /// says nothing of a place or a time.
    static func inChainOrder(_ a: TrackObservation, _ b: TrackObservation) -> Bool {
        if a.timestamp != b.timestamp { return a.timestamp < b.timestamp }
        if a.sourcePath != b.sourcePath { return a.sourcePath < b.sourcePath }
        return a.id.uuidString < b.id.uuidString
    }
    /// A burst: photos taken in the same second, or one second apart, at effectively the same place.
    static let sameInstantSeconds = 1.0
    static let sameInstantMeters = 100.0
    /// Whether `later` is the same stop as `earlier`: two photo positions of one burst. They are one
    /// place on the route, never a hop or a gap between them. A recorded track is left as it is (its
    /// samples are a second apart by design), and an owner's pin is never the one left out.
    static func isSameInstant(_ earlier: TrackObservation, _ later: TrackObservation) -> Bool {
        guard earlier.origin.isPhotoEvidence, later.origin.isPhotoEvidence,
              later.origin != .humanPhotoPlace || earlier.origin == .humanPhotoPlace,
              !isUncertainPhotoCorrection(earlier), !isUncertainPhotoCorrection(later) else { return false }
        let elapsed = later.timestamp.timeIntervalSince(earlier.timestamp)
        return elapsed >= 0 && elapsed <= sameInstantSeconds
            && GeoMath.distance(earlier.coordinate, later.coordinate) <= sameInstantMeters
    }
    private static let stayRadius = 100.0
    private static let minimumStay = 300.0

    /// Ordered by the id's text, which is what the signature has always hashed. The text is made once per element
    /// (a sort that asks for it at every comparison makes it some twenty times per element on a big trip).
    private static func byKey<T>(_ values: [T], _ id: (T) -> UUID) -> [T] {
        values.map { (id($0).uuidString, $0) }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    static func signature(revision: TripRevision, points: [TrackObservation], photos: [TripPhotoMoment], intervals: [SemanticInterval] = [], shutterPairs: [ReviewedShutterPair] = [], coincident: [CoincidentPhotoWaypoint]? = nil) throws -> String {
        struct Input: Encodable {
            let algorithm: String
            let revision: TripRevision
            let points: [TrackObservation]
            let photos: [TripPhotoMoment]
            let intervals: [SemanticInterval]
            let coincident: [CoincidentPhotoWaypoint]?
            let shutterPairs: [ReviewedShutterPair]?
        }
        // Encodes on several threads (40 runs on Windows without a crash); TRAILBACK_PARALLEL_SIGNATURE=0 turns it off.
        if RoutingTuning.workers > 1, points.count + photos.count > 3_000, ProcessInfo.processInfo.environment["TRAILBACK_PARALLEL_SIGNATURE"] != "0" {
            return try parallelSignature(revision: revision, points: points, photos: photos, intervals: intervals, shutterPairs: shutterPairs, coincident: coincident)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let input = Input(algorithm: analysisAlgorithm(points,photos:photos), revision: revision, points: byKey(points) { $0.id }, photos: byKey(photos) { $0.photoID }, intervals: byKey(intervals) { $0.id }, coincident: coincident, shutterPairs: shutterPairs.isEmpty ? nil : shutterPairs)
        return SHA256.hash(data: try encoder.encode(input)).map { String(format: "%02x", $0) }.joined()
    }

    /// `signature` with the long lists encoded on several threads: the object is written key by key in the order `.sortedKeys` gives
    /// (algorithm, coincident, intervals, photos, points, revision, shutterPairs), each list in pieces whose elements are joined
    /// by commas, which is the very text one encoder writes. The same digest.
    static func parallelSignature(revision: TripRevision, points: [TrackObservation], photos: [TripPhotoMoment], intervals: [SemanticInterval] = [],
                                  shutterPairs: [ReviewedShutterPair] = [], coincident: [CoincidentPhotoWaypoint]? = nil,
                                  width: Int = RoutingTuning.workers, pieceSize: Int = 1_500) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func list<T: Encodable>(_ values: [T]) throws -> Data {
            guard values.count > pieceSize, width > 1 else { return try encoder.encode(values) }
            let pieces = stride(from: 0, to: values.count, by: pieceSize).map { Array(values[$0..<min($0 + pieceSize, values.count)]) }
            let encoded = try ParallelWork.orderedMap(pieces, width: width, observesTask: false) { try encoder.encode($0) }
            var out = Data([UInt8(ascii: "[")])
            for (index, piece) in encoded.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                out.append(piece.dropFirst().dropLast())
            }
            out.append(UInt8(ascii: "]"))
            return out
        }
        let sortedPoints = byKey(points) { $0.id }, sortedPhotos = byKey(photos) { $0.photoID }, sortedIntervals = byKey(intervals) { $0.id }
        let algorithm = analysisAlgorithm(points, photos: photos)
        var out = Data("{\"algorithm\":".utf8)
        out.append(try encoder.encode(algorithm))
        if let coincident { out.append(Data(",\"coincident\":".utf8)); out.append(try list(coincident)) }
        out.append(Data(",\"intervals\":".utf8)); out.append(try list(sortedIntervals))
        out.append(Data(",\"photos\":".utf8)); out.append(try list(sortedPhotos))
        out.append(Data(",\"points\":".utf8)); out.append(try list(sortedPoints))
        out.append(Data(",\"revision\":".utf8)); out.append(try encoder.encode(revision))
        if !shutterPairs.isEmpty { out.append(Data(",\"shutterPairs\":".utf8)); out.append(try list(shutterPairs)) }
        out.append(UInt8(ascii: "}"))
        return SHA256.hash(data: out).map { String(format: "%02x", $0) }.joined()
    }

    /// Below this many positions a trip is analysed on the calling thread alone: handing its sources
    /// and its signature to helper threads would cost more than they save.
    static let parallelPointThreshold = 256

    /// `width` 1 works one source after another and the signature last, as before. Above it, each
    /// source's chains (which use only that source's positions) are worked out on their own thread and
    /// put back in source order before the sorts, and the signature is worked out beside them; the
    /// analysis is the one the plain order makes, apart from its freshly drawn ids.
    static func analyze(revision: TripRevision, points: [TrackObservation], photos: [TripPhotoMoment], intervals: [SemanticInterval] = [], shutterPairs: [ReviewedShutterPair] = [], coincident: [CoincidentPhotoWaypoint]? = nil,
                        width: Int = RoutingTuning.workers) throws -> TripAnalysis {
        let parallel = width > 1 && points.count >= parallelPointThreshold
        // Nothing below reads what the signature reads in a way that could change it, and nothing below
        // throws: thrown once the chains are made, its error is the one the plain order throws.
        let earlySignature = parallel ? ParallelWork.started(width: 2) {
            Result { try signature(revision: revision, points: points, photos: photos, intervals: intervals, shutterPairs: shutterPairs, coincident: coincident) }
        } : nil
        var visits: [VisitCandidate] = []
        var movements: [MovementCandidate] = []
        var warnings = ["Stay candidates require at least 5 minutes of samples within 100 m of their first point. Presence between samples is inferred, not continuously observed.",
            "Movement mode alternatives use displacement/time only. They do not identify a train, road, flight or actual traveled geometry."]
        if points.contains(where: { $0.origin == .photoGPS }) {
            warnings.append("사진 EXIF 위치를 포함합니다. 촬영 사이의 체류·이동은 가설이며, 연속 GPS 트랙이나 실제 길을 기록한 것이 아닙니다. 사진 GPS의 수평 오차는 보관된 값이 있는 경우에만 사용합니다.")
        }
        if points.contains(where: { $0.origin == .humanPhotoPlace }) {
            warnings.append("직접 연결한 사진 장소 핀을 포함합니다. 사용자 기록이며 GPS 측정이나 실제 방문·이동의 확정이 아닙니다.")
        }
        if points.contains(where: { $0.origin == .automaticPhotoPlace }) {
            warnings.append("앱이 자동으로 보정한 사진 위치를 포함합니다. 다른 사진들의 위치가 기록된 위치를 반박해 옮긴 추정이며 GPS 측정이 아닙니다. 소유자가 기록된 위치를 고르면 그 위치로 돌아갑니다.")
        }
        if points.contains(where:{ $0.origin == .reviewedPhotoLocation }) {
            warnings.append("검토한 사진 위치 추정을 포함합니다. 원시 기록과 보간 조건에 따른 가설이며, 사진의 GPS 측정이나 실제 촬영 위치·이동의 확정이 아닙니다.")
        }
        let excluded = points.filter { $0.origin == .timelineDerived || (($0.accuracyMeters ?? 0) > maximumAccuracy && !$0.isStandingRough) }
        if !excluded.isEmpty { warnings.append("\(excluded.count) provider-derived or low-accuracy (>200 m) points excluded from stay/movement inference; raw evidence remains available.") }
        let eligible = points.filter { $0.origin != .timelineDerived && ($0.accuracyMeters ?? 0) <= maximumAccuracy }
        if eligible.isEmpty { warnings.append("No eligible location observations. Photo times can still be reviewed; visits and movements remain unknown.") }
        let chainPoints = points.filter { $0.origin != .timelineDerived && (($0.accuracyMeters ?? 0) <= maximumAccuracy || isUncertainPhotoCorrection($0) || $0.isStandingRough) }
        let standingRough = chainPoints.filter(\.isStandingRough).count
        if standingRough > 0 {
            warnings.append("오차가 큰 사진 위치 \(standingRough)개는 앞뒤 위치가 오차보다 훨씬 멀어 동선에 포함했습니다.")
        }
        if chainPoints.contains(where: isUncertainPhotoCorrection) {
            warnings.append("200m를 넘는 범위의 직접 연결한 장소·검토하거나 앱이 보정한 사진 위치는 연속성을 끊어 미확인 구간으로 남깁니다. 그 위치를 무시한 우회 경로를 만들지 않습니다.")
        }
        let pairedRAW = Set(shutterPairs.map(\.rawPointID))
        if !pairedRAW.isEmpty {
            warnings.append("시차 보정을 확인한 RAW·짝사진 \(pairedRAW.count)쌍은 같은 순간에 1m 이내에서 찍혀 동선에서 한 지점으로 셌습니다. 두 사진과 원래 GPS 기록은 모두 남아 있습니다.")
        }
        let redundant = Set((coincident ?? []).flatMap { $0.members.dropFirst().map(\.pointID) })
        let omit = pairedRAW.union(redundant)
        let sources = Dictionary(grouping: chainPoints.filter { !omit.contains($0.id) }, by: \.sourceID)
        let sourceIDs = sources.keys.sorted(by: { $0.uuidString < $1.uuidString })
        let chains = { (sourceID: UUID) in sourceChains(sourceID: sourceID, points: sources[sourceID] ?? []) }
        let perSource: [SourceChains]
        if parallel, sourceIDs.count > 1 {
            // Pure and never cancelled, as the plain loop was; nothing in it throws.
            perSource = try ParallelWork.orderedMap(sourceIDs, width: width, observesTask: false, chains)
            if RoutingTuning.verifies {
                precondition(perSource.map(\.withoutIDs) == sourceIDs.map(chains).map(\.withoutIDs), "trip chains worked out per source on all cores differ from one source at a time")
            }
        } else { perSource = sourceIDs.map(chains) }
        let sameInstant = perSource.reduce(0) { $0 + $1.sameInstant }
        let suspect = perSource.reduce(0) { $0 + $1.suspect }
        visits += perSource.flatMap(\.visits)
        movements += perSource.flatMap(\.movements)
        if sameInstant > 0 {
            warnings.append("같은 순간(1초 이내) 같은 자리에서 찍은 사진 \(sameInstant)장은 동선에서 한 지점으로 셌습니다. 사진과 원래 위치 기록은 모두 남아 있습니다.")
        }
        if suspect > 0 {
            warnings.append("앞뒤 사진과 같은 곳을 떠났다가 지상 수단으로는 불가능한 속도로 돌아온 위치 \(suspect)개는 의심 위치로 보고 동선에서 뺐습니다. 사진과 원래 위치 기록은 모두 남아 있습니다.")
        }
        let inputSignature: String
        if let earlySignature {
            inputSignature = try earlySignature.join().get()
            if RoutingTuning.verifies {
                let plain = try? signature(revision: revision, points: points, photos: photos, intervals: intervals, shutterPairs: shutterPairs, coincident: coincident)
                precondition(plain == inputSignature, "trip signature worked out beside the chains differs")
            }
        } else {
            inputSignature = try signature(revision: revision, points: points, photos: photos, intervals: intervals, shutterPairs: shutterPairs, coincident: coincident)
        }
        var result = TripAnalysis(id: UUID(), tripRevisionID: revision.id, inputSignature: inputSignature, generatedAt: Date(), algorithm: analysisAlgorithm(points,photos:photos) + (shutterPairs.isEmpty ? "" : "+reviewed-shutter-pairs-v1") + (coincident == nil ? "" : "+coincident-exif-v1"),
            visits: visits.sorted { $0.start == $1.start ? $0.sourceID.uuidString < $1.sourceID.uuidString : $0.start < $1.start },
            movements: movements.sorted { $0.start == $1.start ? $0.sourceID.uuidString < $1.sourceID.uuidString : $0.start < $1.start }, photos: photos.sorted { ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture) }, warnings: warnings,
            observationIDs: points.map(\.id), providerIntervals: intervals)
        result.coincidentPhotoWaypoints = coincident
        result.ruleVersion = ruleVersion
        result.reviewedShutterPairs = shutterPairs.isEmpty ? nil : shutterPairs
        return result
    }

    /// What the chains of one source make: its stays and moves in the order they were found, and how
    /// many burst photos and suspect positions it set aside.
    struct SourceChains: Equatable {
        var visits: [VisitCandidate] = []
        var movements: [MovementCandidate] = []
        var sameInstant = 0
        var suspect = 0
        /// The same with every freshly drawn id made one, for comparing two workings-out.
        var withoutIDs: SourceChains {
            let none = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
            return SourceChains(visits: visits.map { .init(id: none, sourceID: $0.sourceID, start: $0.start, end: $0.end, coordinate: $0.coordinate,
                    radiusMeters: $0.radiusMeters, pointIDs: $0.pointIDs, method: $0.method) },
                movements: movements.map { .init(id: none, sourceID: $0.sourceID, start: $0.start, end: $0.end, pointIDs: $0.pointIDs, kind: $0.kind,
                    minimumDistanceMeters: $0.minimumDistanceMeters, modeAlternatives: $0.modeAlternatives, method: $0.method) },
                sameInstant: sameInstant, suspect: suspect)
        }
    }

    /// The chains of one source, from its own positions only.
    private static func sourceChains(sourceID: UUID, points: [TrackObservation]) -> SourceChains {
        var visits: [VisitCandidate] = [], movements: [MovementCandidate] = [], sameInstant = 0
        // A lone photo position that jumps away and back is suspect: no travel is drawn to it, and
        // the chain runs on between its neighbours. A recorded track, an owner's pin and a broad
        // correction (which breaks the chain by its own rule) are never set aside here.
        let jumps = Set(RecallConnectorBuilder.loneJumps(points.sorted(by: inChainOrder).map {
            .init(time: $0.timestamp, coordinate: $0.coordinate,
                pinned: !$0.origin.isPhotoEvidence || $0.origin == .humanPhotoPlace || isUncertainPhotoCorrection($0) || $0.isStandingRough)
        }).map(\.index))
        let samples = points.sorted(by: inChainOrder)
            .enumerated().filter { !jumps.contains($0.offset) }.map(\.element)
        var chain: [TrackObservation] = []
        var pendingBoundary: TrackObservation?
        func unknownPlaceGap(_ first: TrackObservation, _ last: TrackObservation) {
            movements.append(MovementCandidate(id: UUID(), sourceID: sourceID, start: first.timestamp, end: last.timestamp,
                pointIDs: [first.id,last.id], kind: .gap, minimumDistanceMeters: nil, modeAlternatives: [.unknown],
                method: first.origin == .reviewedPhotoLocation || last.origin == .reviewedPhotoLocation ? "reviewed-photo-location-boundary-v1; broad inferred position cannot be a precise routing waypoint or silently bypassed"
                    : (first.origin == .automaticPhotoPlace || last.origin == .automaticPhotoPlace ? "automatic-photo-place-boundary-v1; broad app-inferred photo position cannot be a precise routing waypoint or silently bypassed"
                    : "human-photo-place-boundary-v1; broad human pin cannot be treated as a precise routing waypoint or silently bypassed")))
        }
        for sample in samples {
            if isUncertainPhotoCorrection(sample) {
                if let previous = chain.last ?? pendingBoundary { unknownPlaceGap(previous,sample) }
                analyzeChain(chain, visits: &visits, movements: &movements)
                chain = []; pendingBoundary = sample; continue
            }
            if let boundary = pendingBoundary {
                unknownPlaceGap(boundary,sample); pendingBoundary = nil
                chain.append(sample); continue
            }
            if let previous = chain.last {
                // A burst is one stop: its later photos add no step to the chain and never cut it.
                if isSameInstant(previous, sample) { sameInstant += 1; continue }
                let elapsed = sample.timestamp.timeIntervalSince(previous.timestamp)
                let distance = GeoMath.distance(previous.coordinate, sample.coordinate)
                if previous.segmentID != sample.segmentID || elapsed <= 0 || elapsed > maximumGap || distance / elapsed > 500 {
                    analyzeChain(chain, visits: &visits, movements: &movements)
                    movements.append(MovementCandidate(id: UUID(), sourceID: sourceID, start: previous.timestamp, end: sample.timestamp,
                        pointIDs: [previous.id, sample.id], kind: .gap, minimumDistanceMeters: nil, modeAlternatives: [.unknown],
                        method: "Unknown: track boundary, duplicate/conflicting time, gap over 10 minutes, or implausible sample speed. No path connects these observations."))
                    chain = []
                }
            }
            chain.append(sample)
        }
        analyzeChain(chain, visits: &visits, movements: &movements)
        return SourceChains(visits: visits, movements: movements, sameInstant: sameInstant, suspect: jumps.count)
    }

    private static func analyzeChain(_ chain: [TrackObservation], visits: inout [VisitCandidate], movements: inout [MovementCandidate]) {
        guard let first = chain.first else { return }
        var membership: [UUID: UUID] = [:]
        var anchorIndex = 0
        func finishStay(_ end: Int) {
            guard end > anchorIndex, chain[end].timestamp.timeIntervalSince(chain[anchorIndex].timestamp) >= minimumStay else { return }
            let slice = chain[anchorIndex...end]
            let coordinate = chain[anchorIndex].coordinate
            let radius = slice.map { GeoMath.distance(coordinate, $0.coordinate) + ($0.accuracyMeters ?? 25) }.max() ?? 25
            let hasHumanPin = slice.contains { $0.origin == .humanPhotoPlace }
            let hasReviewedPosition = slice.contains { $0.origin == .reviewedPhotoLocation }
            let hasAutomaticPosition = slice.contains { $0.origin == .automaticPhotoPlace }
            let visit = VisitCandidate(id: UUID(), sourceID: first.sourceID, start: chain[anchorIndex].timestamp, end: chain[end].timestamp,
                coordinate: coordinate, radiusMeters: radius, pointIDs: slice.map(\.id),
                method: hasReviewedPosition ? "reviewed-photo-position-stay-v1; includes reviewed position hypotheses, not a continuous measured track; candidate requires review"
                    : hasAutomaticPosition ? "automatic-photo-position-stay-v1; includes app-inferred photo positions, not observed samples; candidate requires review" : (hasHumanPin ? "photo-place-stay-v1; includes human-recorded photo places, not a continuous measured track; candidate requires review" : "anchor-radius-stay-v1; first observed coordinate; reported accuracy or assumed 25 m margin; candidate requires human review"))
            visits.append(visit)
            for point in slice { membership[point.id] = visit.id }
        }
        for index in chain.indices.dropFirst() {
            if GeoMath.distance(chain[anchorIndex].coordinate, chain[index].coordinate) > stayRadius {
                finishStay(index - 1)
                anchorIndex = index
            }
        }
        finishStay(chain.count - 1)
        let humanPinIDs = Set(chain.filter { $0.origin == .humanPhotoPlace }.map(\.id))
        let reviewedPositionIDs = Set(chain.filter { $0.origin == .reviewedPhotoLocation }.map(\.id))
        let automaticPositionIDs = Set(chain.filter { $0.origin == .automaticPhotoPlace }.map(\.id))
        var activeStart: TrackObservation?
        var activeEnd = first.timestamp
        var activeIDs: [UUID] = []
        var activeDistance = 0.0
        var activeModes: [TravelMode] = []
        func finishMovement() {
            guard let start = activeStart else { return }
            movements.append(MovementCandidate(id: UUID(), sourceID: first.sourceID, start: start.timestamp, end: activeEnd,
                pointIDs: activeIDs, kind: .movement, minimumDistanceMeters: activeDistance,
                modeAlternatives: activeModes, method: activeIDs.contains(where:{ reviewedPositionIDs.contains($0) }) ? "reviewed-photo-position-displacement-v1; reviewed positions and modes are hypotheses, not observed track geometry"
                    : activeIDs.contains(where: { automaticPositionIDs.contains($0) }) ? "automatic-photo-position-displacement-v1; includes app-inferred photo positions; displacement and modes are hypotheses, not observed track geometry" : (activeIDs.contains(where: { humanPinIDs.contains($0) }) ? "photo-place-displacement-v1; includes human-recorded photo places; displacement and modes are hypotheses, not observed track geometry" : "sample-displacement-v1; distance joins samples and is not a network route; speed bands are uncalibrated hypotheses")))
            activeStart = nil; activeIDs = []; activeDistance = 0
        }
        for (before, after) in zip(chain, chain.dropFirst()) {
            if let stay = membership[before.id], stay == membership[after.id] {
                finishMovement()
                continue
            }
            let displacement = GeoMath.distance(before.coordinate, after.coordinate)
            let elapsed = after.timestamp.timeIntervalSince(before.timestamp)
            let alternatives = modes(speed: displacement / elapsed)
            if activeStart != nil, activeEnd == before.timestamp, activeModes == alternatives {
                activeIDs.append(after.id); activeDistance += displacement; activeEnd = after.timestamp
            } else {
                finishMovement()
                activeStart = before; activeEnd = after.timestamp; activeIDs = [before.id, after.id]
                activeDistance = displacement; activeModes = alternatives
            }
        }
        finishMovement()
    }

    /// Steps of a chain are at most ten minutes apart, so none is long enough to be a flight on its
    /// own: a step faster than any ground vehicle is unknown, not a flight.
    static func modes(speed: Double) -> [TravelMode] {
        if speed < 2.5 { return [.unknown, .walking, .cycling, .road] }
        if speed < 12 { return [.unknown, .cycling, .road, .rail] }
        if speed < 85 { return [.unknown, .road, .rail] }
        return [.unknown]
    }
}
