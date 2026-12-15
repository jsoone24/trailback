import Foundation

/// Compare an uninterrupted repeated EXIF fix with an independently timed camera stream.
/// Neither catalog membership nor close timestamps establish that the travelers stayed together.
struct RepeatedFixBracketIndex {
    typealias Fact = LibrarySession.PhotoSimilarityFacts
    private struct Stream: Hashable { let source: UUID, folder: String, model: String }
    private let timed: [Fact]
    private let eligible: Set<UUID>
    private let runs: [UUID: PhotoMetadataSuggestion.RepeatedFix]

    init(_ facts: [UUID: Fact], timed: [Fact]) throws {
        self.timed = timed // ordered by instant, then catalog ID, including ineligible observations
        eligible = Set(facts.values.filter(RepeatedCameraFixIndex.hasOriginalFix).map(\.photoID))
        runs = try RepeatedCameraFixIndex.build(facts: facts, eligible: eligible, requested: eligible)
    }

    func hasRun(_ id: UUID) -> Bool { runs[id] != nil }

    /// Every reference belongs to the very same uninterrupted original GPS run.
    func sharedRun(for references: [Fact]) -> PhotoMetadataSuggestion.RepeatedFix? {
        Self.sharedRun(for: references, in: runs)
    }

    static func sharedRun(for references: [Fact], in runs: [UUID: PhotoMetadataSuggestion.RepeatedFix]) -> PhotoMetadataSuggestion.RepeatedFix? {
        guard references.count >= 2, let first = references.first, let run = runs[first.photoID],
              references.dropFirst().allSatisfy({ runs[$0.photoID]?.recordDigest == run.recordDigest }) else { return nil }
        return run
    }

    func suggestion(for target: Fact, revision: TripRevision) throws -> PhotoMetadataSuggestion? {
        guard let run = runs[target.photoID], let time = target.time, let gps = target.coordinate,
              let model = target.camera?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let low = time.addingTimeInterval(-120), high = time.addingTimeInterval(120)
        var lo = 0, hi = timed.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if timed[mid].time! < low { lo = mid + 1 } else { hi = mid }
        }
        var streams = [Stream: [Fact]]()
        for other in timed[lo...] {
            if other.time! > high { break }
            guard let name = other.camera?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  name != model else { continue }
            streams[.init(source: other.catalogSourceID, folder: other.catalogFolder, model: name), default: []].append(other)
        }
        // Multiple independent streams can represent different travelers; never pick the most convenient one.
        guard streams.count == 1, let photos = streams.values.first,
              let before = photos.last(where: { $0.time! < time })?.time,
              let after = photos.first(where: { $0.time! > time })?.time else { return nil }
        let anchors = photos.filter { before <= $0.time! && $0.time! <= after }
        guard let first = anchors.first, let center = first.coordinate,
              anchors.count <= 8, anchors.allSatisfy({ ref in
                  guard eligible.contains(ref.photoID), runs[ref.photoID] == nil, let point = ref.coordinate else { return false }
                  let errors = (ref.metadata.horizontalPositioningErrorMeters ?? 0) + (target.metadata.horizontalPositioningErrorMeters ?? 0)
                  return GeoMath.distance(gps, point) >= 200 + errors
              }) else { return nil }
        var areaCandidate = true
        for i in anchors.indices {
            for j in anchors.indices where j > i {
                let delta = anchors[j].time!.timeIntervalSince(anchors[i].time!)
                let distance = GeoMath.distance(anchors[i].coordinate!, anchors[j].coordinate!)
                guard distance <= 100 else { return nil }
                if distance > max(15, 3 * delta) { areaCandidate = false }
            }
        }
        let refs = anchors.map(\.metadataReference)
        struct Identity: Encodable {
            let revision: UUID, method: String, run: PhotoMetadataSuggestion.RepeatedFix
            let target: PhotoMetadataSuggestion.Reference, references: [PhotoMetadataSuggestion.Reference]
        }
        let identity = Identity(revision: revision.id, method: PhotoMetadataSuggestion.repeatedBracketMethod, run: run,
                                target: target.metadataReference, references: refs)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return .init(id: FileDigest.sha256(try encoder.encode(identity)), tripID: revision.trip.id,
            tripRevisionID: revision.id, target: identity.target, references: refs, issue: .suspectLocation,
            proposedCoordinate: areaCandidate ? center : nil, radiusMeters: areaCandidate ? max(250, anchors.map { GeoMath.distance(center, $0.coordinate!) + ($0.metadata.horizontalPositioningErrorMeters ?? 0) }.max() ?? 0) : nil,
            earliestReferenceTime: before, latestReferenceTime: after, similarityResultID: nil,
            reasons: ["이 카메라의 사진 \(run.count)장에 같은 GPS가 연속으로 기록됐습니다. 같은 좌표의 반복만으로는 촬영 위치를 확인할 수 없습니다.",
                      areaCandidate ? "다른 카메라로 직전과 직후에 찍은 사진은 서로 가까운 곳을 가리킵니다. 두 카메라가 당시 같은 곳에 있었는지 사진을 비교한 뒤 이 사진 한 장에만 적용하세요." :
                      "다른 카메라의 앞뒤 사진은 가까운 곳이지만 짧은 시간에 위치가 달라졌습니다. 이동이나 GPS 오차일 수 있어 사진만 비교하고 보정 핀은 제안하지 않습니다."],
            method: identity.method, repeatedBracketRun: run)
    }
}
