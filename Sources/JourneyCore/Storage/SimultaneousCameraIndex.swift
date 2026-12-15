import Foundation

/// Two EXIF clocks agreeing on a second do not establish co-travel or identify a faulty clock.
struct SimultaneousCameraIndex {
    typealias Fact = LibrarySession.PhotoSimilarityFacts
    private struct Fix {
        let fact: Fact
        let model: String
        let time: Date
        let location: GeoCoordinate
        let error: Double
    }
    private let instants: [Date: [Fix]]
    private let byModel: [String: [Fix]]
    private let byID: [UUID: Fix]

    private let runs: [UUID: PhotoMetadataSuggestion.RepeatedFix]

    init(_ facts: [UUID: Fact]) throws {
        let fixes = facts.values.compactMap { fact -> Fix? in
            guard RepeatedCameraFixIndex.hasOriginalFix(fact), let time = fact.time,
                  let location = fact.coordinate, let model = fact.camera?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            let error = fact.metadata.horizontalPositioningErrorMeters ?? 0
            return Fix(fact: fact, model: model, time: time, location: location, error: error)
        }.sorted { $0.time != $1.time ? $0.time < $1.time : $0.fact.photoID.uuidString < $1.fact.photoID.uuidString }
        instants = Dictionary(grouping: fixes, by: \.time).filter { Set($0.value.map(\.model)).count > 1 }
        byModel = Dictionary(grouping: fixes, by: \.model)
        byID = Dictionary(uniqueKeysWithValues: fixes.map { ($0.fact.photoID, $0) })
        runs = try RepeatedCameraFixIndex.build(facts: facts, eligible: Set(byID.keys),
            requested: Set(instants.values.flatMap { $0.map { $0.fact.photoID } }))
    }

    func suggestion(for id: UUID, revision: TripRevision) -> PhotoMetadataSuggestion? {
        guard let target = byID[id], let cohort = instants[target.time] else { return nil }
        var farthest: Fix?, separation = 0.0
        for other in cohort where other.model != target.model {
            let distance = GeoMath.distance(target.location, other.location)
            if distance > max(100, target.error + other.error), distance > separation {
                farthest = other; separation = distance
            }
        }
        guard let partner = farthest else { return nil }
        let evidence = PhotoMetadataSuggestion.SimultaneousContext(targetNeighbors: neighbors(target), comparisonNeighbors: neighbors(partner),
            targetRun: runs[id], comparisonRun: runs[partner.fact.photoID])
        let targetRef = target.fact.metadataReference, otherRef = partner.fact.metadataReference
        struct Identity: Encodable {
            let revision: UUID, method: String, target: PhotoMetadataSuggestion.Reference,
                comparison: PhotoMetadataSuggestion.Reference, evidence: PhotoMetadataSuggestion.SimultaneousContext
        }
        let method = "simultaneous-camera-gps-v1"
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(Identity(revision: revision.id, method: method, target: targetRef,
                                                     comparison: otherRef, evidence: evidence)) else { return nil }
        return .init(id: FileDigest.sha256(data), tripID: revision.trip.id, tripRevisionID: revision.id,
            target: targetRef, references: [otherRef], issue: .suspectLocation, proposedCoordinate: nil, radiusMeters: nil,
            earliestReferenceTime: target.time, latestReferenceTime: target.time, similarityResultID: nil,
            reasons: ["서로 다른 모델의 사진에 같은 촬영 시각과 떨어진 GPS가 기록됐습니다. 일행이 따로 있었거나 시계·GPS가 달랐을 수 있습니다."],
            method: method, simultaneousContext: evidence)
    }

    /// One nearest earlier and later eligible EXIF photo within two minutes per model.
    /// Among equal-time neighbors use catalog identity, never the coordinate nearest to the target.
    private func neighbors(_ target: Fix) -> [PhotoMetadataSuggestion.Reference] {
        guard let stream = byModel[target.model] else { return [] }
        func bound(_ time: Date, afterEqual: Bool = false) -> Int {
            var lo = 0, hi = stream.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if stream[mid].time < time || (afterEqual && stream[mid].time == time) { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
        let earlier = bound(target.time) - 1, later = bound(target.time, afterEqual: true)
        var neighbors = [Fix]()
        if earlier >= 0, target.time.timeIntervalSince(stream[earlier].time) <= 120 {
            neighbors.append(stream[bound(stream[earlier].time)])
        }
        if later < stream.count, stream[later].time.timeIntervalSince(target.time) <= 120 { neighbors.append(stream[later]) }
        return neighbors.map { $0.fact.metadataReference }
    }
}
