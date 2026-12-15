import Foundation

/// A reviewed photo-position hypothesis keeps the exact source support that produced it.
enum PhotoGeotagRouteEvidence {
    enum CorrectionError: Error, LocalizedError {
        case staleClock
        var errorDescription:String? { String(localized: "위치 검토 후 사진 시각이 바뀌었습니다. 새 위치 제안을 검토하거나 사진에 기록된 GPS로 명시적으로 복원한 뒤 동선을 계산하세요.") }
    }
    struct Proof: Codable, Equatable {
        let sourceID: UUID
        let sourceDigest: String
        let sourceKind: EvidenceKind
        let points: [TrackObservation]
    }
    static func prepare(revision:PhotoLocationRevision,time:Date,clockRevisionID:UUID?,source:EvidenceSource,points:[TrackObservation]) throws -> Proof {
        guard source.pointCount >= points.count else { throw LibraryError.temporal(String(localized: "위치 제안의 출처 지점 수가 일치하지 않습니다.")) }
        let proof = Proof(sourceID:source.id,sourceDigest:source.contentDigest,sourceKind:source.kind,points:points)
        try validate(proof,revision:revision,time:time,clockRevisionID:clockRevisionID)
        return proof
    }
    static func validate(_ proof:Proof,revision:PhotoLocationRevision,time:Date,clockRevisionID:UUID?) throws {
        let estimate = try validateSupport(proof,revision:revision,time:time,clockRevisionID:clockRevisionID)
        if estimate.kind == .interpolated, estimate.parameters == nil {
            throw LibraryError.temporal(String(localized: "이전 위치 보간에는 계산 조건이 없습니다. 새 위치 제안을 받아 검토한 뒤 경로를 계산하세요."))
        }
        let expected = GeotagInterpolator.estimate(at:time,points:proof.points,
            maximumGap:estimate.parameters?.maximumGap ?? 600,maximumSpeed:estimate.parameters?.maximumSpeed ?? 70)
        guard let expected, expected.coordinate == estimate.coordinate, expected.kind == estimate.kind,
              expected.sourceID == estimate.sourceID, expected.evidencePointIDs == estimate.evidencePointIDs,
              expected.radiusMeters == estimate.radiusMeters, expected.method == estimate.method, expected.parameters == estimate.parameters,
              estimate.assumptions == nil || expected.assumptions == estimate.assumptions else {
            throw LibraryError.temporal(String(localized: "보관한 위치 제안을 원시 근거와 계산 조건으로 다시 계산할 수 없습니다. 위치 제안을 다시 검토하세요."))
        }
    }
    /// Legacy sidecar export may retain a reviewed conditional estimate whose old parameters
    /// are absent. Its current time and raw source support still have to be verified.
    static func validateSupport(_ proof:Proof,revision:PhotoLocationRevision,time:Date,clockRevisionID:UUID?) throws -> LocationEstimate {
        guard let estimate = revision.estimate, revision.manualAnchor == nil,
              revision.clockRevisionID == clockRevisionID, revision.correctedTime == time,
              time.timeIntervalSince1970.isFinite, estimate.radiusMeters.isFinite, estimate.radiusMeters >= 0,
              proof.sourceID == estimate.sourceID, proof.sourceKind == .gpx || proof.sourceKind == .googleTimeline,
              proof.sourceDigest.count == 64, proof.sourceDigest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              (1...2).contains(proof.points.count), proof.points.map(\.id) == estimate.evidencePointIDs,
              Set(estimate.evidencePointIDs).count == estimate.evidencePointIDs.count,
              proof.points.allSatisfy({ $0.sourceID == proof.sourceID && $0.origin.isTrackEvidence && $0.timestamp.timeIntervalSince1970.isFinite && ($0.accuracyMeters.map { $0.isFinite && $0 >= 0 } ?? true) }) else {
            throw LibraryError.temporal(String(localized: "검토한 사진 위치의 시각·출처·지점 근거가 일치하지 않습니다. 위치 제안을 다시 확인하세요."))
        }
        for point in proof.points { _ = try GeoCoordinate(latitude:point.coordinate.latitude,longitude:point.coordinate.longitude) }
        _ = try GeoCoordinate(latitude:estimate.coordinate.latitude,longitude:estimate.coordinate.longitude)
        return estimate
    }
}
