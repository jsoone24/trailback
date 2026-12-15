import Foundation

extension LibrarySession {
    /// Verify one bounded set against one current temporal snapshot and verify each
    /// raw source once. Read-only: the caller owns any atomic insertion transaction.
    func prepareGeotagRevisions(_ proposals: [GeotagProposal], reason: String = "User accepted derived location") throws -> [PhotoLocationRevision] {
        guard (1...32).contains(proposals.count), Set(proposals.map(\.photoID)).count == proposals.count else {
            throw LibraryError.temporal(String(localized: "서로 다른 사진1~32장의 위치 제안을 확인하세요."))
        }
        try Task.checkCancellation()
        let snapshot = try temporalSnapshot()
        let photos = Dictionary(uniqueKeysWithValues: try database.photos().map { ($0.id, $0) })
        let sources = Dictionary(uniqueKeysWithValues: snapshot.sources.map { ($0.id, $0) })
        let points = Dictionary(uniqueKeysWithValues: snapshot.points.map { ($0.id, $0) })
        var revisions: [PhotoLocationRevision] = [], proofs: [PhotoGeotagRouteEvidence.Proof] = []
        for proposal in proposals {
            try Task.checkCancellation()
            guard snapshot.clockRevision(for: proposal.photoID)?.id == proposal.clockRevisionID else {
                throw LibraryError.temporal(String(localized: "사진의 촬영 시각이 변경됐습니다. 위치를 다시 추정한 뒤 검토하세요."))
            }
            guard let photo = photos[proposal.photoID],
                  let time = try CameraClock.resolve(photo.metadata, parameters: snapshot.clockParameters(for: photo.id)).corrected,
                  time == proposal.correctedTime, let source = sources[proposal.estimate.sourceID] else {
                throw LibraryError.temporal(String(localized: "사진 시각이나 위치 제안의 출처가 바뀌었습니다. 새 위치 제안을 검토하세요."))
            }
            let revision = PhotoLocationRevision(id: UUID(), photoID: proposal.photoID, estimate: proposal.estimate,
                correctedTime: proposal.correctedTime, clockRevisionID: proposal.clockRevisionID, createdAt: Date(),
                reason: reason, supersedesID: snapshot.locationRevision(for: proposal.photoID)?.id)
            proofs.append(try PhotoGeotagRouteEvidence.prepare(revision: revision, time: time, clockRevisionID: proposal.clockRevisionID,
                source: source, points: proposal.estimate.evidencePointIDs.compactMap { points[$0] }))
            revisions.append(revision)
        }
        try verifyPhotoGeotagRouteProofs(proofs, temporal: snapshot)
        try Task.checkCancellation()
        return revisions
    }
}
