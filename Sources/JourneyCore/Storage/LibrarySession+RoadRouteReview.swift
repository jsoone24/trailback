import Foundation

extension LibrarySession {
    @discardableResult public func reviewRoadRoute(proposalID: UUID, pathID: UUID?, reason: String) throws -> RoadRouteReview {
        try writeRoadRouteReview(proposalID: proposalID, pathID: pathID, reason: reason, expectedReviewID: nil, checkExpectedReview: false)
    }

    /// UI edits bind the review that was visible when the action began. nil means
    /// the caller saw no previous review; it is not permission to overwrite one.
    @discardableResult public func reviewRoadRoute(proposalID: UUID, pathID: UUID?, reason: String, expectedReviewID: UUID?) throws -> RoadRouteReview {
        try writeRoadRouteReview(proposalID: proposalID, pathID: pathID, reason: reason, expectedReviewID: expectedReviewID, checkExpectedReview: true)
    }

    private func writeRoadRouteReview(proposalID: UUID, pathID: UUID?, reason: String, expectedReviewID: UUID?, checkExpectedReview: Bool) throws -> RoadRouteReview {
        try Task.checkCancellation()
        try database.execute("BEGIN IMMEDIATE")
        do {
            let review = try makeRoadRouteReview(proposalID: proposalID, pathID: pathID, reason: reason,
                expectedReviewID: expectedReviewID, checkExpectedReview: checkExpectedReview)
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return review
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    func makeRoadRouteReview(proposalID: UUID, pathID: UUID?, reason: String, expectedReviewID: UUID?, checkExpectedReview: Bool) throws -> RoadRouteReview {
        guard let bytes = try database.rows("SELECT payload FROM entities WHERE id=? AND kind='roadProposal'",
            [.text(proposalID.uuidString)]).first else { throw LibraryError.temporal(String(localized: "선택한 도로 경로가 없습니다. 목록을 다시 여세요.")) }
        let proposal = try JSONDecoder().decode(RoadRouteProposal.self, from: bytes)
        guard proposal.id == proposalID else { throw LibraryError.temporal(String(localized: "저장된 도로 경로의 식별 정보가 일치하지 않습니다.")) }
        let previous = try database.rows("""
            SELECT payload FROM entities WHERE kind='roadReview'
            AND json_extract(CAST(payload AS TEXT),'$.proposalID')=? ORDER BY rowid DESC LIMIT 1
            """, [.text(proposalID.uuidString)]).first.map { try JSONDecoder().decode(RoadRouteReview.self, from: $0) }
        if checkExpectedReview, previous?.id != expectedReviewID {
            throw LibraryError.temporal(String(localized: "경로 검토가 다른 창에서 바뀌었습니다. 최신 결과를 다시 열고 검토해주세요."))
        }
        let workspace = try tripWorkspace(tripID: proposal.tripID)
        guard !workspace.isAnalysisStale, workspace.analysis?.id == proposal.analysisID else { throw LibraryError.temporal(String(localized: "여행 자료가 바뀌었습니다. 다시 분석하고 경로를 계산한 뒤 검토하세요.")) }
        _ = try rawNetwork(datasetID: proposal.datasetID)
        var verifiedTrackSources = Set<UUID>()
        try verifyRoutingTrackSupport(proposal.supportingTrackPoints ?? [],verified:&verifiedTrackSources)
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reason.count <= 4000 else { throw LibraryError.temporal(String(localized: "경로를 선택한 근거를 4,000자 이내로 입력하세요.")) }
        if let pathID {
            guard proposal.hasCurrentTiming else { throw LibraryError.temporal(String(localized: "이전 차량 속도 기준의 후보입니다. 새 기준으로 다시 계산한 뒤 경로를 선택하세요.")) }
            let partitions = try activeRecallRoutePartitions(workspace: workspace)
            let mode = try acceptedRecallMovementModes(workspace: workspace)[proposal.movementID]
            guard proposal.matchesMovementMode(mode) || partitions.contains(where: { $0.proposalIDs.contains(proposal.id) }) else {
                throw LibraryError.temporal(String(localized: "기록에 선택한 이동 수단과 다른 경로입니다. 이 경로를 사용하려면 먼저 구간의 이동 수단을 변경하세요."))
            }
            guard partitions.allSatisfy({ !$0.scope.contains(proposal) || $0.proposalIDs.contains(proposal.id) }) else {
                throw LibraryError.temporal(String(localized: "이 이동은 수단별 단계로 검토했습니다. 전체 경로를 덮어쓰려면 이동 단계 편집에서 수정해주세요."))
            }
            guard let option = proposal.options.first(where: { $0.id == pathID }), option.path.feasibleUnderProfile != false else {
                throw LibraryError.temporal(String(localized: "기록 시간 안에 이동할 수 있는 경로를 선택하세요. 이동 수단과 경유 위치, 촬영 시각을 먼저 확인하세요."))
            }
        }
        let review = RoadRouteReview(id: UUID(), proposalID: proposalID, pathID: pathID, reason: reason, createdAt: Date(), supersedesID: previous?.id)
        try database.insert(review, id: review.id, kind: "roadReview")
        return review
    }

}
