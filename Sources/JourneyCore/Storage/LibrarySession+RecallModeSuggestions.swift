import Foundation

extension LibrarySession {
    public func prepareRecallModeSuggestions(tripID: UUID, movementID: UUID) throws -> RecallRouteModeSuggestionPreview {
        try database.execute("BEGIN DEFERRED")
        do {
            let workspace = try tripWorkspace(tripID: tripID)
            guard !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis,
                  let movement = analysis.movements.first(where: { $0.id == movementID }), let end = movement.pointIDs.last else {
                throw LibraryError.temporal(String(localized: "현재 여행의 위치·시각 자료를 다시 분석한 뒤 이동 수단 제안을 확인하세요."))
            }
            let prepared = try prepareRecallRouteStages(tripID: tripID, movementID: movementID, datasetID: nil,
                boundaries: [.init(endObservationID: end, mode: .unknown)])
            let result = try readRecallModeSuggestions(workspace: workspace, movementID: movementID,
                input: prepared.input, sourceDigests: prepared.sourceDigests)
            try Task.checkCancellation()
            try database.execute("COMMIT"); return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    func readRecallModeSuggestions(workspace: TripWorkspace, movementID: UUID, input: RecallRouteStageInput,
        sourceDigests: [String: String]) throws -> RecallRouteModeSuggestionPreview {
        guard !workspace.isAnalysisStale, let analysis = workspace.analysis else { throw unverifiedModeInterpretation() }
        let tripID = workspace.revision.trip.id
        let intervals = workspace.intervals.filter { $0.kind == .activity && $0.start < input.points[input.points.count - 1].timestamp && $0.end > input.points[0].timestamp }
        guard intervals.count <= 10_000 else { throw LibraryError.temporal(String(localized: "이동 해석을10,000개 이하로 나누어 검토해주세요.")) }
        let sources = try temporalSnapshot().sources
        var digests = sourceDigests
        let selectedIDs = Set(workspace.revision.trip.evidenceSourceIDs)
        let selectedTimelines = sources.filter { selectedIDs.contains($0.id) && $0.kind == .googleTimeline }
        guard selectedTimelines.count <= 64, Set(intervals.map(\.sourceID)).isSubset(of: Set(selectedTimelines.map(\.id))) else {
            throw unverifiedModeInterpretation()
        }
        for source in selectedTimelines {
            try Task.checkCancellation()
            let id = source.id, values = intervals.filter { $0.sourceID == source.id }
            guard let raw = try rawEvidence(sourceID: id) else { throw unverifiedModeInterpretation() }
            let parsed = try EvidenceImporter.parse(raw, kind: source.kind, title: source.title, sourceID: id)
            let relevant = parsed.intervals.filter { $0.kind == .activity && $0.start < input.points[input.points.count - 1].timestamp && $0.end > input.points[0].timestamp }
            guard parsed.source.contentDigest == source.contentDigest,
                  Set(parsed.intervals.map(\.sourcePath)).count == parsed.intervals.count,
                  Set(values.map(\.sourcePath)).count == values.count,
                  Set(values.map(\.sourcePath)) == Set(relevant.map(\.sourcePath)) else { throw unverifiedModeInterpretation() }
            let original = Dictionary(uniqueKeysWithValues: relevant.map { ($0.sourcePath, $0) })
            for retained in values {
                guard let entry = original[retained.sourcePath] else { throw unverifiedModeInterpretation() }
                // Parser allocates fresh interval IDs; all source content must match.
                let aligned = SemanticInterval(id: retained.id, sourceID: entry.sourceID, sourcePath: entry.sourcePath,
                    kind: entry.kind, start: entry.start, end: entry.end, startCoordinate: entry.startCoordinate,
                    endCoordinate: entry.endCoordinate, label: entry.label, providerType: entry.providerType,
                    providerProbabilityRaw: entry.providerProbabilityRaw)
                guard aligned == retained else { throw unverifiedModeInterpretation() }
            }
            digests[id.uuidString] = source.contentDigest
        }
        let state = try tripReviewSnapshot(), intervalIDs = Set(intervals.map(\.id))
        let latest = Dictionary(state.reviews.filter { $0.analysisID == analysis.id && intervalIDs.contains($0.candidateID) }
            .map { ($0.candidateID, $0) }, uniquingKeysWith: { _, newer in newer })
        let intervalReviews = latest.values.sorted { $0.candidateID.uuidString < $1.candidateID.uuidString }
        let suggestions = try RecallRouteModeSuggestions.make(input: input, intervals: intervals, intervalReviews: intervalReviews)
        let review = state.review(for: movementID, analysisID: analysis.id)
        let result = RecallRouteModeSuggestionPreview(tripID: tripID, tripRevisionID: workspace.revision.id,
            analysisID: analysis.id, analysisSignature: analysis.inputSignature, movementID: movementID,
            input: input, sourceDigests: digests, movementReview: review, intervalReviews: intervalReviews, suggestions: suggestions)
        return result
    }

    private func unverifiedModeInterpretation() -> LibraryError {
        .temporal(String(localized: "수단 제안의 이동 해석이 Timeline 원문과 다르거나 누락됐습니다. 위치 자료에서 원문의 방문·활동 해석을 다시 읽거나 검증된 백업을 확인해주세요. 한 번에 Timeline 자료64개 이하를 비교합니다."))
    }
}
