import Foundation

extension LibrarySession {
    /// Verify each immutable raw source once, while keeping every photo's exact supporting IDs bound.
    /// The proofs' own checks are lookups and are made first, in order; the track sources the proofs
    /// before the first failing one bring are then checked together, in the order one proof at a time
    /// reaches them, so up to `width` originals (the session's workers when nil) are parsed side by side
    /// and the library's track is read once rather than once for each proof. The error thrown is the one
    /// checking proof by proof meets first: a failing source of an earlier proof, else that proof's own.
    func verifyPhotoGeotagRouteProofs(_ proofs:[PhotoGeotagRouteEvidence.Proof],temporal:TemporalSnapshot, width: Int? = nil) throws {
        guard !proofs.isEmpty else { return }
        let sources = Dictionary(uniqueKeysWithValues:temporal.sources.map { ($0.id,$0) })
        let points = Dictionary(uniqueKeysWithValues:temporal.points.map { ($0.id,$0) })
        var reached = Set<UUID>(), order: [UUID] = [], failed: Error? = nil
        for proof in proofs {
            try Task.checkCancellation()
            guard let source = sources[proof.sourceID], source.kind == proof.sourceKind, source.contentDigest == proof.sourceDigest,
                  proof.points.allSatisfy({ points[$0.id] == $0 }) else {
                failed = LibraryError.temporal(String(localized: "검토한 사진 위치의 원시 출처·지점이 바뀌었습니다. 검증된 백업이나 새 위치 제안을 확인하세요."))
                break
            }
            let pending = Set(proof.points.map(\.sourceID)).subtracting(reached)
            order += Array(pending); reached.formUnion(pending)
        }
        if !order.isEmpty {
            var verified = Set<UUID>()
            try verifyRoutingTrackSources(order, verified: &verified, width: width ?? routingWorkers)
        }
        if let failed { throw failed }
    }
}
