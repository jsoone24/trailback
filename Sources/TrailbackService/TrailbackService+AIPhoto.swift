import Foundation
import JourneyCore

/// 사진 설명 읽기와 검토 (`ArchiveStore+AI`): the local model reads a photo's scene, the owner keeps, edits or drops what it
/// said, and the kept words are the "reviewed descriptions" the photo search reads. The same ledger, the same requests and the
/// same model as the Mac app.
struct AIPolicyInfo: Encodable, Sendable { let policy: String; let model: String? }
struct AIReviewInfo: Encodable, Sendable {
    let reviewID: UUID; let decision: String; let text: String; let reason: String; let createdAt: Date
}
struct AISceneInfo: Encodable, Sendable { let text: String; let visibleText: [String]; let clues: [String]; let uncertainties: [String] }
struct AIHypothesisInfo: Encodable, Sendable { let title: String; let reason: String; let uncertainty: String }
struct AICorrelationInfo: Encodable, Sendable { let hypotheses: [AIHypothesisInfo]; let contradictions: [String]; let questions: [String] }
struct AIResultInfo: Encodable, Sendable {
    let resultID: UUID
    var scene: AISceneInfo? = nil
    var correlation: AICorrelationInfo? = nil
    var validationIssue: String? = nil
    var review: AIReviewInfo? = nil
    var reviews: [AIReviewInfo] = []
}
struct AIJobInfo: Encodable, Sendable {
    let jobID: UUID
    /// scene or correlation.
    let stage: String
    let stageTitle: String
    /// queued, completed, failed, cancelled or uncertain (sent, answer unknown).
    let state: String
    let createdAt: Date
    let model: String
    /// Why a queued request cannot go on as it is (settings changed, consent expired).
    var blockReason: String? = nil
    /// The photo or its time facts changed since the request was prepared.
    var inputNotice: String? = nil
    var result: AIResultInfo? = nil
    /// What the owner is offered to keep: the scene and its text, or the hypotheses.
    var suggestedText: String? = nil
}
struct AIStateResult: Encodable, Sendable {
    let vision: AIPolicyInfo
    let correlation: AIPolicyInfo
    let jobs: [AIJobInfo]
    /// The words the photo search reads for this photo: the newest kept or edited review.
    let reviewedText: String?
}
struct AIStateParams: Decodable { let photoID: UUID; let tripID: UUID? }
struct AIModelInfo: Encodable, Sendable { let name: String; let size: Int64 }
struct AISetPolicyParams: Decodable { let feature: String; let policy: String; let model: String? }
struct AIReadParams: Decodable {
    let photoID: UUID; let tripID: UUID?; let includeText: Bool?; let forceNew: Bool?; let confirmed: Bool?; let acknowledgePressure: Bool?
}
struct AICorrelateParams: Decodable { let resultID: UUID; let forceNew: Bool?; let confirmed: Bool?; let acknowledgePressure: Bool? }
struct AIRunParams: Decodable { let jobID: UUID; let acknowledgePressure: Bool? }
struct AIJobParams: Decodable { let jobID: UUID }
struct AIReviewParams: Decodable { let resultID: UUID; let decision: String; let text: String; let reason: String? }
struct AIReviewIDParams: Decodable { let reviewID: UUID }
struct AIResultParams: Decodable { let resultID: UUID }
struct AIOk: Encodable, Sendable { let ok: Bool }
struct AIRawResult: Encodable, Sendable { let text: String }
struct AIAsk: Encodable, Sendable { let stage: String; let bytes: Int }
struct AIStarted: Encodable, Sendable {
    var jobID: UUID? = nil
    /// The same request was answered before: its saved result is open, nothing was sent.
    var cached: Bool? = nil
    /// The policy is ask and the owner has not allowed this request: call again with `confirmed`.
    var asks: AIAsk? = nil
}

extension TrailbackService {
    private static func policyInfo(_ policy: AIFeaturePolicyRevision?) -> AIPolicyInfo {
        let value = policy?.policy == .cloud ? AIPrivacyPolicy.off : (policy?.policy ?? .off)
        return AIPolicyInfo(policy: value.rawValue, model: policy?.model)
    }

    private static func stageTitle(_ job: AIPhotoJob) -> String {
        if job.stage == .correlation {
            return OllamaPhotoAnalysis.isMapPlaceCorrelationTemplate(job.request.templateVersion) ? String(localized: "지도 장소 후보 대조") : String(localized: "여행 자료 대조")
        }
        return job.request.templateVersion == OllamaPhotoAnalysis.sceneOnlyTemplateVersion ? String(localized: "장면 읽기 · 글자 전사 제외") : String(localized: "장면·글자 읽기")
    }

    /// Why a queued request cannot go on (`ArchiveStore.queuedAIBlockReason`).
    private static func blockReason(_ job: AIPhotoJob, in state: AIPhotoSnapshot, now: Date = Date()) -> String? {
        guard let policy = state.ledger.policy(for: job.request.feature), policy.policy != .off else { return String(localized: "이 기능은 현재 사용하지 않도록 설정되어 있습니다.") }
        guard let reservation = state.ledger.reservations.first(where: { $0.id == job.reservationID }), reservation.policyRevisionID == policy.id,
              policy.model == job.request.model, policy.providerID == job.request.providerID else { return String(localized: "이 요청을 준비한 뒤 설정이 바뀌었습니다. 새 요청으로 다시 준비하세요.") }
        guard reservation.monthUTC == String(ClockReadings.utc(now).prefix(7)) else { return String(localized: "이전 달에 준비한 요청입니다. 현재 자료로 새 요청을 준비하세요.") }
        if policy.policy == .ask || policy.policy == .cloud {
            guard let grant = state.ledger.consents.first(where: { $0.id == reservation.consentID }), grant.consent.expiresAt > now else {
                return String(localized: "이번 요청의 허용 시간이 지났습니다. 새 요청에서 범위를 다시 확인하세요.")
            }
        }
        return nil
    }

    private static func reviewInfo(_ review: AIPhotoReviewRevision) -> AIReviewInfo {
        AIReviewInfo(reviewID: review.id, decision: review.decision.rawValue, text: review.text, reason: review.reason, createdAt: review.createdAt)
    }

    /// What the owner is offered to keep for a result (`ArchiveStore.editAIPhotoReview`).
    private static func suggestedText(_ result: AIPhotoResult) -> String? {
        if let scene = result.scene { return ([scene.scene] + scene.visibleText).joined(separator: "\n") }
        return result.correlation.map { $0.hypotheses.map { "\($0.title)\n\($0.reason)" }.joined(separator: "\n\n") }
    }

    func aiState(_ input: AIStateParams) async throws -> AIStateResult {
        let session = try openSession()
        let state = try await session.aiPhotoSnapshot()
        var jobs: [AIJobInfo] = []
        for job in state.jobs.filter({ $0.context.photoID == input.photoID }).reversed() {
            let status = state.state(for: job.id) ?? .queued
            var info = AIJobInfo(jobID: job.id, stage: job.stage == .scene ? "scene" : "correlation", stageTitle: Self.stageTitle(job),
                                 state: status.rawValue, createdAt: job.createdAt, model: job.request.model)
            if status == .queued { info.blockReason = Self.blockReason(job, in: state) }
            do { try await session.validateCurrentAIPhotoInput(jobID: job.id) }
            catch { info.inputNotice = error.localizedDescription }
            if let result = state.results.last(where: { $0.jobID == job.id }) {
                var out = AIResultInfo(resultID: result.id, validationIssue: result.validationIssue)
                out.scene = result.scene.map { AISceneInfo(text: $0.scene, visibleText: $0.visibleText, clues: $0.clues, uncertainties: $0.uncertainties) }
                out.correlation = result.correlation.map { correlation in
                    AICorrelationInfo(hypotheses: correlation.hypotheses.map { AIHypothesisInfo(title: $0.title, reason: $0.reason, uncertainty: $0.uncertainty.rawValue) },
                                      contradictions: correlation.contradictions, questions: correlation.questions)
                }
                let reviews = state.reviews.filter { $0.resultID == result.id }.sorted { $0.createdAt < $1.createdAt }
                out.reviews = reviews.map(Self.reviewInfo)
                out.review = reviews.last.map(Self.reviewInfo)
                info.result = out
                info.suggestedText = Self.suggestedText(result)
            }
            jobs.append(info)
        }
        let reviewedText = snapshot?.photoContentIndex.document(for: input.photoID)?.text
        return AIStateResult(vision: Self.policyInfo(state.ledger.policy(for: .vision)),
                             correlation: Self.policyInfo(state.ledger.policy(for: .evidenceCorrelation)), jobs: jobs, reviewedText: reviewedText)
    }

    func aiModels() async throws -> [AIModelInfo] {
        do { return try await OllamaClient().models().filter(\.isLocalArtifactCandidate).map { AIModelInfo(name: $0.name, size: $0.size) } }
        catch { throw ServiceError(kind: "ollamaUnavailable", message: String(localized: "Ollama에 연결할 수 없습니다. 실행 상태를 확인한 뒤 모델을 새로고침하세요.")) }
    }

    func aiSetPolicy(_ input: AISetPolicyParams) async throws -> AIPolicyInfo {
        let session = try openSession()
        let feature: AIFeature
        switch input.feature {
        case "vision": feature = .vision
        case "evidenceCorrelation": feature = .evidenceCorrelation
        default: throw ServiceError(code: -32602, kind: "invalid", message: "feature는 vision 또는 evidenceCorrelation입니다")
        }
        guard let policy = AIPrivacyPolicy(rawValue: input.policy), policy != .cloud else {
            throw ServiceError(code: -32602, kind: "invalid", message: "policy는 off, local, ask 중 하나입니다")
        }
        if policy != .off {
            guard let model = input.model else { throw ServiceError(code: -32602, kind: "invalid", message: "model이 필요합니다") }
            let report = try await OllamaClient().inspect(model: model)
            guard report.isOnDeviceCandidate, report.advertisedCapabilities.contains("completion"),
                  feature != .vision || report.advertisedCapabilities.contains("vision") else { throw AIPhotoError.invalidContext }
        }
        let saved = try await session.setAIFeaturePolicy(feature: feature, policy: policy, providerID: policy == .off ? nil : "ollama",
            model: policy == .off ? nil : input.model, maximumOperationMicros: 0, reason: "사용자가 사진 AI 설정에서 선택")
        return Self.policyInfo(saved)
    }

    /// 사진 읽기 (`ArchiveStore.analyzeAIPhoto`).
    func aiReadPhoto(_ input: AIReadParams) async throws -> AIStarted {
        let session = try openSession()
        let state = try await session.aiPhotoSnapshot()
        guard let policy = state.ledger.policy(for: .vision), policy.policy != .off, let model = policy.model else {
            throw ServiceError(kind: "policyOff", message: String(localized: "사진 읽기를 사용하려면 설정에서 로컬 모델과 사용 방식을 선택하세요."))
        }
        guard policy.policy == .local || policy.policy == .ask else {
            throw ServiceError(kind: "policyOff", message: String(localized: "클라우드 제공자가 연결되어 있지 않습니다."))
        }
        let client = try OllamaClient(), report = try await client.inspect(model: model)
        let source: AIPhotoImageSource = snapshot?.unavailablePhotoIDs.contains(input.photoID) == true ? .storedPreview : .original
        let photo = try await session.prepareAIPhotoInput(photoID: input.photoID, tripID: input.tripID, imageSource: source)
        let prepared = (input.includeText ?? false)
            ? try OllamaPhotoAnalysis.prepareScene(input: photo, report: report, endpoint: client.endpoint)
            : try OllamaPhotoAnalysis.prepareSceneOnly(input: photo, report: report, endpoint: client.endpoint)
        return try await aiQueue(photo, prepared, report: report, policy: policy.policy, sourceResultID: nil, forceNew: input.forceNew ?? false,
                                 confirmed: input.confirmed == true, acknowledgePressure: input.acknowledgePressure == true, client: client)
    }

    /// 여행 자료 대조 (`ArchiveStore.prepareAIPhotoCorrelation`).
    func aiCorrelate(_ input: AICorrelateParams) async throws -> AIStarted {
        let session = try openSession()
        let state = try await session.aiPhotoSnapshot()
        guard let result = state.results.first(where: { $0.id == input.resultID }), let scene = result.scene else {
            throw ServiceError(kind: "notFound", message: String(localized: "대조할 원래 사진 설명을 찾지 못했습니다. 사진부터 다시 읽어주세요."))
        }
        guard let policy = state.ledger.policy(for: .evidenceCorrelation), policy.policy != .off, let model = policy.model,
              policy.policy == .local || policy.policy == .ask else {
            throw ServiceError(kind: "policyOff", message: String(localized: "여행 자료 대조를 사용하려면 설정에서 사용 방식을 선택하세요."))
        }
        let photo = try await session.aiPhotoInput(jobID: result.jobID), client = try OllamaClient()
        let report = try await client.inspect(model: model)
        let prepared = try OllamaPhotoAnalysis.prepareCorrelation(input: photo, scene: scene, report: report, endpoint: client.endpoint)
        return try await aiQueue(photo, prepared, report: report, policy: policy.policy, sourceResultID: result.id, forceNew: input.forceNew ?? false,
                                 confirmed: input.confirmed == true, acknowledgePressure: input.acknowledgePressure == true, client: client)
    }

    private func aiQueue(_ photo: AIPhotoInput, _ prepared: AIPreparedPhotoRequest, report: OllamaCapabilityReport, policy: AIPrivacyPolicy,
                         sourceResultID: UUID?, forceNew: Bool, confirmed: Bool, acknowledgePressure: Bool, client: OllamaClient) async throws -> AIStarted {
        let session = try openSession()
        var consent: UUID? = nil
        if policy == .ask {
            guard confirmed else {
                return AIStarted(asks: AIAsk(stage: prepared.stage == .scene ? "scene" : "correlation", bytes: prepared.body.count))
            }
            consent = try await session.grantAIConsent(for: prepared.request, expiresAt: Date(timeIntervalSinceNow: 300), maximumCostMicros: 0).id
        }
        let job = try await session.enqueueAIPhoto(input: photo, prepared: prepared, report: report, sourceResultID: sourceResultID,
                                                   consentID: consent, forceNew: forceNew)
        if try await session.aiPhotoSnapshot().state(for: job.id) == .completed { return AIStarted(jobID: job.id, cached: true) }
        return AIStarted(jobID: try aiExecute(job, acknowledgePressure: acknowledgePressure, client: client).jobID)
    }

    /// Sends a queued request as a job; memory pressure keeps it queued and says so (`aiBlocked`).
    private func aiExecute(_ job: AIPhotoJob, acknowledgePressure: Bool, client: OllamaClient) throws -> JobStarted {
        let mode: AIResourceExecutionMode = acknowledgePressure ? .userAcknowledgedPressure : .automatic
        let activity = job.stage == .scene ? String(localized: "로컬 모델이 사진을 읽는 중…") : String(localized: "로컬 모델이 여행 자료를 대조하는 중…")
        let id = job.id
        return try startWork(activity: activity, failureTitle: String(localized: "사진 설명을 만들지 못했습니다")) { session, _, done in
            done.aiJob = id
            do {
                let result = try await session.executeAIPhotoJob(jobID: id, client: client, executionMode: mode)
                if result.validationIssue != nil {
                    done.status = String(localized: "응답을 보관했지만 형식이나 근거를 확인하지 못했습니다. 원문을 확인하세요.")
                } else {
                    done.status = result.scene != nil || !(result.correlation?.hypotheses.isEmpty ?? true)
                        ? String(localized: "분석을 보관했습니다. 내용을 검토한 뒤 설명으로 남겨주세요.")
                        : String(localized: "대조 결과를 보관했습니다. 연결할 후보는 아직 없습니다.")
                }
            } catch AIPhotoError.resourceLimited(let reason) {
                done.aiBlocked = reason
                done.status = String(localized: "요청을 보내지 않고 대기열에 보관했습니다.")
            }
        }
    }

    func aiRun(_ input: AIRunParams) async throws -> JobStarted {
        let session = try openSession()
        let state = try await session.aiPhotoSnapshot()
        guard let job = state.jobs.first(where: { $0.id == input.jobID }) else { throw ServiceError(kind: "notFound", message: "요청을 찾지 못했습니다") }
        if let reason = Self.blockReason(job, in: state) { throw ServiceError(kind: "blocked", message: reason) }
        return try aiExecute(job, acknowledgePressure: input.acknowledgePressure == true, client: try OllamaClient())
    }

    func aiCancelQueued(_ input: AIJobParams) async throws -> AIOk {
        try await openSession().cancelQueuedAIPhotoJob(jobID: input.jobID)
        return AIOk(ok: true)
    }

    /// 설명으로 남기기, 고쳐서 남기기, 제외 (`ArchiveStore.saveAIPhotoReview`): the photo search reads what is kept.
    func aiReview(_ input: AIReviewParams) async throws -> AIReviewInfo {
        let session = try openSession()
        guard let decision = AIPhotoReviewRevision.Decision(rawValue: input.decision) else {
            throw ServiceError(code: -32602, kind: "invalid", message: "decision은 keep, edit, dismiss 중 하나입니다")
        }
        let saved = try await session.reviewAIPhoto(resultID: input.resultID, decision: decision, text: input.text, reason: input.reason ?? "")
        snapshot = try await session.snapshot()
        return Self.reviewInfo(saved)
    }

    func aiRestoreReview(_ input: AIReviewIDParams) async throws -> AIReviewInfo {
        let session = try openSession()
        guard let review = try await session.aiPhotoSnapshot().reviews.first(where: { $0.id == input.reviewID }) else {
            throw ServiceError(kind: "notFound", message: "검토 기록을 찾지 못했습니다")
        }
        let saved = try await session.reviewAIPhoto(resultID: review.resultID, decision: review.decision, text: review.text, reason: "이전 검토 복원: \(review.reason)")
        snapshot = try await session.snapshot()
        return Self.reviewInfo(saved)
    }

    func aiRaw(_ input: AIResultParams) async throws -> AIRawResult {
        let raw = try await openSession().aiPhotoRawResponse(resultID: input.resultID)
        return AIRawResult(text: String(data: raw, encoding: .utf8) ?? String(localized: "UTF-8 텍스트가 아닌 응답 · \(raw.count)바이트"))
    }
}
