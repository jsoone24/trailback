import SwiftUI
import JourneyCore

@MainActor @Observable
final class PhotoSemanticSearchController {
    enum Phase { case idle, preparing, confirming, running, blocked, failed }
    @ObservationIgnored weak var store: ArchiveStore?
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var generation = UUID()
    var phase = Phase.idle
    var policy: AIFeaturePolicyRevision?
    var selectedPolicy = AIPrivacyPolicy.off
    var settingsExpanded = false
    var initializedSettings = false
    var draft: PhotoSemanticSearchDraft?
    var result: PhotoSemanticSearchResult?
    var notice = ""
    var error = ""
    var completedDescriptions = 0
    var resources: AIHostResourceSnapshot?

    init(store: ArchiveStore) { self.store = store }

    var isWorking: Bool { phase == .preparing || phase == .running }
    var activeResult: PhotoSemanticSearchResult? {
        guard let result, result.key == store?.photoSemanticKey else { return nil }
        return result
    }
    var canAcknowledgePressure: Bool {
        guard let resources else { return false }
        return resources.pressure != .unavailable && resources.reclaimableBytes != nil
    }

    func contextDidChange(clearResult: Bool = false, userCancelled: Bool = false) {
        generation = UUID(); task?.cancel(); task = nil
        if let draft {
            let ids = draft.jobIDs.values.filter { !draft.cachedJobIDs.contains($0) && !draft.progress.completedJobIDs.contains($0) }, session = draft.session
            Task { for id in ids { try? await session.cancelQueuedAISemanticTextJob(jobID: id) } }
        }
        draft = nil; phase = .idle; error = ""; notice = userCancelled ? String(localized: "의미 검색을 중단했습니다. 보관한 응답은 유지됩니다.") : ""
        completedDescriptions = 0; resources = nil
        if clearResult { result = nil }
    }

    func reset() { contextDidChange(clearResult: true); policy = nil; selectedPolicy = .off; initializedSettings = false; settingsExpanded = false }

    func loadPolicy() async {
        guard let store, let session = store.session, let url = store.libraryURL else { return }
        let token = generation
        do {
            let ledger = try await session.aiLedgerSnapshot()
            try Task.checkCancellation()
            guard generation == token, store.libraryURL == url else { return }
            policy = ledger.policy(for: .photoSearch)
            if !initializedSettings { selectedPolicy = policy?.policy == .cloud ? .off : (policy?.policy ?? .off); initializedSettings = true }
        } catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }

    func applyPolicy() {
        guard let store, !store.isBusy, let session = store.session, let url = store.libraryURL else { return }
        let choice = selectedPolicy
        contextDidChange(clearResult: true)
        let token = generation; phase = .preparing
        task = Task {
            defer { if generation == token { task = nil } }
            do {
                if choice != .off {
                    let report = try await OllamaClient().inspect(model: OllamaPhotoAnalysis.preferredVisionModel)
                    guard report.isOnDeviceCandidate, report.advertisedCapabilities.contains("completion") else { throw LocalSemanticError.unavailable }
                }
                try Task.checkCancellation()
                guard generation == token, store.libraryURL == url else { throw CancellationError() }
                policy = try await session.setAIFeaturePolicy(feature: .photoSearch, policy: choice,
                    providerID: choice == .off ? nil : "ollama", model: choice == .off ? nil : OllamaPhotoAnalysis.preferredVisionModel,
                    maximumOperationMicros: 0, reason: "사용자가 사진 의미 검색에서 선택")
                guard generation == token, store.libraryURL == url else { return }
                settingsExpanded = false; phase = .idle; notice = String(localized: "의미 검색 설정을 저장했습니다. 검색 버튼으로 시작하세요.")
            } catch { finish(error, token: token) }
        }
    }

    func begin() {
        guard let store, !store.isBusy, let session = store.session, let key = store.photoSemanticKey, !key.documents.isEmpty else { return }
        contextDidChange(clearResult: true)
        let token = generation; phase = .preparing; notice = String(localized: "검토한 설명과 검색 범위 확인 중…")
        task = Task {
            defer { if generation == token { task = nil } }
            do {
                await loadPolicy(); try ensure(key, token: token)
                guard let policy, [.local, .ask].contains(policy.policy), policy.model == OllamaPhotoAnalysis.preferredVisionModel else {
                    phase = .idle; settingsExpanded = true; notice = String(localized: "의미 검색의 사용 방식을 먼저 선택하세요."); return
                }
                let client = try OllamaClient(), report = try await client.inspect(model: OllamaPhotoAnalysis.preferredVisionModel)
                try ensure(key, token: token)
                let building = Task.detached { try AISemanticMatchingPlan(query: key.query, documents: key.documents, report: report, endpoint: client.endpoint) }
                let plan = try await withTaskCancellationHandler { try await building.value } onCancel: { building.cancel() }
                try ensure(key, token: token)
                let history = try await session.aiSemanticTextSnapshot()
                var cached: [String: UUID] = [:]
                var progress = try AISemanticMatchingProgress(plan: plan)
                for batch in plan.batches {
                    try ensure(key, token: token)
                    if let job = history.jobs.last(where: { $0.inputFingerprint == batch.input.fingerprint && $0.request.fingerprint == batch.prepared.request.fingerprint && history.state(for: $0.id) == .completed }) {
                        let matches = try await session.validatedAISemanticMatches(jobID: job.id)
                        try progress.accept(batchID: batch.id, jobID: job.id, matches: matches); cached[batch.id] = job.id
                    }
                }
                try ensure(key, token: token)
                draft = PhotoSemanticSearchDraft(key: key, plan: plan, report: report, session: session, policyID: policy.id,
                    jobIDs: cached, cachedJobIDs: Set(cached.values), progress: progress)
                if progress.processedDescriptionCount > 0 || progress.isComplete { try await publishProgress(token: token) }
                if policy.policy == .ask, draft?.newRequestCount ?? 0 > 0 { phase = .confirming; notice = String(localized: "이번 검색의 범위를 확인하세요.") }
                else { try await executeDraft(token: token, mode: .automatic) }
            } catch { finish(error, token: token) }
        }
    }

    func confirm() {
        guard phase == .confirming, let draft else { return }
        let token = generation; phase = .running
        task = Task {
            defer { if generation == token { task = nil } }
            do {
                for batch in draft.pendingBatches {
                    try ensure(draft.key, token: token)
                    let grant = try await draft.session.grantAIConsent(for: batch.prepared.request, expiresAt: Date(timeIntervalSinceNow: 300), maximumCostMicros: 0)
                    try ensure(draft.key, token: token); self.draft?.grants[batch.id] = grant.id
                    self.draft?.grantExpirations[batch.id] = grant.consent.expiresAt
                }
                try await executeDraft(token: token, mode: .automatic)
            } catch { finish(error, token: token) }
        }
    }

    func resume(mode: AIResourceExecutionMode = .automatic) {
        guard phase == .blocked, draft != nil else { return }
        let token = generation; phase = .running; error = ""
        task = Task {
            defer { if generation == token { task = nil } }
            do { try await executeDraft(token: token, mode: mode) } catch { finish(error, token: token) }
        }
    }

    func ensure(_ key: PhotoSemanticSearchKey, token: UUID) throws {
        try Task.checkCancellation()
        guard generation == token, let store, !store.isBusy, store.photoSemanticKey == key else { throw CancellationError() }
    }

    func finish(_ failure: Error, token: UUID) {
        guard generation == token else { return }
        phase = failure is CancellationError ? .idle : .failed
        error = failure is CancellationError ? "" : failure.localizedDescription
        notice = failure is CancellationError ? String(localized: "검색을 중단했습니다. 완료한 결과만 표시합니다.") : String(localized: "새로 준비해 다시 검색할 수 있습니다.")
    }

    func showRaw(jobID: UUID) {
        guard let store, let session = store.session else { return }
        store.perform {
            guard let result = try await session.aiSemanticTextSnapshot().results.last(where: { $0.jobID == jobID }) else { throw LocalSemanticError.invalidResponse }
            let bytes = try await session.aiSemanticTextRawResponse(resultID: result.id)
            store.aiRawDraft = AIPhotoRawDraft(text: String(decoding: bytes, as: UTF8.self))
        }
    }
}
