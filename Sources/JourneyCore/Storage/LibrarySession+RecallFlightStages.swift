import Foundation

extension LibrarySession {
    func prepareRecallFlightStage(workspace: TripWorkspace, points: [TrackObservation]) throws -> [RecallFlightStageOption] {
        guard let first = points.first, let last = points.last, last.timestamp > first.timestamp else { return [] }
        let state = try flightRouteSnapshot()
        let evidence = state.evidence.filter { source in
            let annotation = source.annotation
            return source.tripID == workspace.revision.trip.id && annotation.departure >= first.timestamp &&
                annotation.arrival <= last.timestamp && GeoMath.distance(first.coordinate, annotation.from) <= 10_000 &&
                GeoMath.distance(last.coordinate, annotation.to) <= 10_000
        }
        guard evidence.count <= 8 else { throw LibraryError.temporal(String(localized: "이 시간대의 항공 자료가 많습니다. 항공 기록에서 출발·도착과 시각을 먼저 정리하세요.")) }
        var result: [RecallFlightStageOption] = []
        for source in evidence {
            try Task.checkCancellation()
            let track = workspace.observations.filter {
                $0.origin.isTrackEvidence && $0.timestamp >= source.annotation.departure && $0.timestamp <= source.annotation.arrival
            }
            let kind: FlightGeometry.Kind = track.count >= 2 ? .recordedTrackSamples : .greatCircleFallback
            let proposal = try proposeFlightRoute(tripID: workspace.revision.trip.id, evidenceID: source.id, kind: kind,
                includedObservationIDs: kind == .recordedTrackSamples ? track.map(\.id) : nil, persist: false)
            // A conflicting real track never falls back to an invented complete path.
            guard proposal.fitsEvidenceBounds else { continue }
            result.append(.init(label: source.annotation.label, proposal: proposal, latestReviewID: state.review(for: proposal.id)?.id))
        }
        return result
    }

    func recallFlightStageReviewSignature(_ stages: [RecallRouteStagePreviewItem], roadSignature: String) throws -> String {
        let references = stages.flatMap(\.flightOptions).map { "\($0.proposal.requestSignature):\($0.latestReviewID?.uuidString ?? "unreviewed")" }.sorted()
        guard !references.isEmpty else { return roadSignature }
        return FileDigest.sha256(Data((roadSignature + references.joined(separator: "|")).utf8))
    }
}
