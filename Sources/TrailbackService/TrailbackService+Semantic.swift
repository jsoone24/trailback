import Foundation
import JourneyCore

/// 사진 의미 검색 (`PhotoSemanticSearchController`): the owner's reviewed photo descriptions are matched to a query by
/// the local model (Ollama), batch by batch. The Mac and this core use the same plan, the same ledger and the same model,
/// so nothing here needs an embedding of its own.
struct SemanticPolicyResult: Encodable, Sendable {
    /// off, local or ask (the Mac's 사용 방식).
    let policy: String
    let model: String
    /// How many reviewed descriptions the library holds.
    let descriptions: Int
}
struct SemanticPolicyParams: Decodable { let policy: String }
struct SemanticSearchParams: Decodable {
    let query: String
    /// The photos the list shows now; every reviewed description when absent.
    let photoIDs: [UUID]?
    /// The owner allowed this search (policy ask).
    let confirmed: Bool?
    /// Go on although the free memory is below what the model needs (the Mac's 그래도 계속).
    let acknowledgePressure: Bool?
}
struct SemanticMatchInfo: Encodable, Sendable { let photoID: UUID; let reviewID: UUID; let reason: String }
struct SemanticResult: Encodable, Sendable {
    let matches: [SemanticMatchInfo]
    /// Descriptions the search could not read (too long or not plain text).
    let excluded: Int
    let complete: Bool
}
struct SemanticSearchStarted: Encodable, Sendable {
    /// The search running; its answer comes in job.done `semantic`.
    var jobID: UUID? = nil
    /// Everything was answered before: no job.
    var result: SemanticResult? = nil
    /// Set when the policy is ask and the owner has not allowed this search yet: call again with `confirmed`.
    var asks: SemanticAsk? = nil
}
struct SemanticAsk: Encodable, Sendable { let requests: Int; let descriptions: Int; let bytes: Int }

extension TrailbackService {
    func semanticPolicy() async throws -> SemanticPolicyResult {
        let session = try openSession()
        let policy = try await session.aiLedgerSnapshot().policy(for: .photoSearch)
        let chosen = policy?.policy == .cloud ? AIPrivacyPolicy.off : (policy?.policy ?? .off)
        return SemanticPolicyResult(policy: chosen.rawValue, model: OllamaPhotoAnalysis.preferredVisionModel,
                                    descriptions: snapshot?.photoContentIndex.count ?? 0)
    }

    func setSemanticPolicy(_ input: SemanticPolicyParams) async throws -> SemanticPolicyResult {
        let session = try openSession()
        guard let choice = AIPrivacyPolicy(rawValue: input.policy), choice != .cloud else {
            throw ServiceError(code: -32602, kind: "invalid", message: "policy는 off, local, ask 중 하나입니다")
        }
        if choice != .off {
            let report = try await OllamaClient().inspect(model: OllamaPhotoAnalysis.preferredVisionModel)
            guard report.isOnDeviceCandidate, report.advertisedCapabilities.contains("completion") else { throw LocalSemanticError.unavailable }
        }
        try await session.setAIFeaturePolicy(feature: .photoSearch, policy: choice, providerID: choice == .off ? nil : "ollama",
            model: choice == .off ? nil : OllamaPhotoAnalysis.preferredVisionModel, maximumOperationMicros: 0, reason: "사용자가 사진 의미 검색에서 선택")
        return try await semanticPolicy()
    }

    func semanticSearch(_ input: SemanticSearchParams) async throws -> SemanticSearchStarted {
        let session = try openSession()
        let query = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw ServiceError(code: -32602, kind: "invalid", message: "검색어가 비어 있습니다") }
        guard let index = snapshot?.photoContentIndex else { throw ServiceError(kind: "noLibrary", message: "보관함이 열려 있지 않습니다") }
        let documents = (input.photoIDs.map { ids in ids.compactMap { index.document(for: $0) } } ?? index.documents)
            .sorted { $0.photoID.uuidString < $1.photoID.uuidString }
        guard !documents.isEmpty else {
            throw ServiceError(kind: "noDescriptions", message: String(localized: "검토한 사진 설명이 없어 의미 검색을 할 수 없습니다"))
        }
        guard let policy = try await session.aiLedgerSnapshot().policy(for: .photoSearch), [.local, .ask].contains(policy.policy),
              policy.model == OllamaPhotoAnalysis.preferredVisionModel else {
            throw ServiceError(kind: "policyOff", message: String(localized: "의미 검색의 사용 방식을 먼저 선택하세요."))
        }
        let client = try OllamaClient()
        let report = try await client.inspect(model: OllamaPhotoAnalysis.preferredVisionModel)
        let building = Task.detached { try AISemanticMatchingPlan(query: query, documents: documents, report: report, endpoint: client.endpoint) }
        let plan = try await withTaskCancellationHandler { try await building.value } onCancel: { building.cancel() }
        // Answers kept from an earlier search of the same words are taken as they are.
        let history = try await session.aiSemanticTextSnapshot()
        var progress = try AISemanticMatchingProgress(plan: plan)
        for batch in plan.batches {
            if let job = history.jobs.last(where: { $0.inputFingerprint == batch.input.fingerprint && $0.request.fingerprint == batch.prepared.request.fingerprint
                                                    && history.state(for: $0.id) == .completed }) {
                try progress.accept(batchID: batch.id, jobID: job.id, matches: try await session.validatedAISemanticMatches(jobID: job.id))
            }
        }
        let pending = plan.batches.filter { !progress.completedBatchIDs.contains($0.id) }
        @Sendable func result(_ progress: AISemanticMatchingProgress) -> SemanticResult {
            SemanticResult(matches: progress.matches.values.sorted { $0.photoID.uuidString < $1.photoID.uuidString }
                .map { SemanticMatchInfo(photoID: $0.photoID, reviewID: $0.reviewID, reason: $0.reason) },
                           excluded: progress.excludedDescriptionCount, complete: progress.isComplete)
        }
        if pending.isEmpty { return SemanticSearchStarted(result: result(progress)) }
        if policy.policy == .ask, input.confirmed != true {
            let photos = Set(pending.flatMap { $0.input.context.descriptions ?? [] }.compactMap(\.photoID))
            return SemanticSearchStarted(asks: SemanticAsk(requests: pending.count, descriptions: photos.count,
                                                           bytes: pending.reduce(0) { $0 + $1.prepared.body.count }))
        }
        let asks = policy.policy == .ask, start = progress
        let mode: AIResourceExecutionMode = input.acknowledgePressure == true ? .userAcknowledgedPressure : .automatic
        let started = try startWork(activity: String(localized: "남은 설명을 대조하고 있습니다."), failureTitle: String(localized: "의미 검색을 마치지 못했습니다")) { session, show, done in
            var progress = start
            for (number, batch) in pending.enumerated() {
                try Task.checkCancellation()
                show(String(localized: "남은 설명을 대조하고 있습니다."), Double(number) / Double(pending.count))
                let consent = asks ? try await session.grantAIConsent(for: batch.prepared.request, expiresAt: Date(timeIntervalSinceNow: 300), maximumCostMicros: 0).id : nil
                let queued = try await session.enqueueAISemanticText(input: batch.input, prepared: batch.prepared, report: report, consentID: consent)
                let outcome: AISemanticTextResult
                do { outcome = try await session.executeAISemanticTextJob(jobID: queued.id, client: client, executionMode: mode) }
                catch AIPhotoError.resourceLimited(let reason) {
                    // As the Mac's blocked state: the owner may go on anyway (`acknowledgePressure`); done answers are kept.
                    done.semanticBlocked = reason
                    return
                }
                guard outcome.validationIssue == nil else { throw LocalSemanticError.invalidResponse }
                try progress.accept(batchID: batch.id, jobID: queued.id, matches: try await session.validatedAISemanticMatches(jobID: queued.id))
            }
            done.semantic = result(progress)
        }
        return SemanticSearchStarted(jobID: started.jobID)
    }
}
