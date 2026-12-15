import SwiftUI
import JourneyCore

extension ArchiveStore {
    var aiPhotoJobs: [AIPhotoJob] { (aiState?.jobs ?? []).filter { $0.context.photoID == selectedPhotoID }.reversed() }
    var aiSelectedJob: AIPhotoJob? { aiPhotoJobs.first { $0.id == aiSelectedJobID } ?? aiPhotoJobs.first }
    var aiSelectedResult: AIPhotoResult? { aiState?.results.last { $0.jobID == aiSelectedJob?.id } }
    func resetAI() {
        semanticSearch.reset()
        aiState = nil; aiModels = []; aiResources = nil; aiSelectedJobID = nil; aiTripID = nil; aiNotice = ""
        aiChapterPhotoHandoff = nil; aiRecallReturnTripID = nil
        aiIncludesTextTranscription = false
        aiInputIsCurrent = nil; aiInputNotice = ""
        showsAISettings = false; aiConsentDraft = nil; aiReviewDraft = nil; aiRawDraft = nil
    }
    func openRecallScenePhoto(_ photoID: UUID) {
        guard let workspace = tripWorkspace, !workspace.isHistorical, !isBusy,
              workspace.revision.trip.photoIDs.contains(photoID) else { return }
        aiChapterPhotoHandoff = nil
        aiRecallReturnTripID = workspace.revision.trip.id
        selectedPhotoID = photoID; aiSelectedJobID = photoContentIndex.document(for: photoID)?.jobID
        navigation = "ai"
    }
    func openChapterScenePhoto(_ photoID: UUID, workspace: JournalWorkspace, composer: AIJournalComposer) {
        guard session != nil, !isBusy, !protectJournalEdits(),
              journalWorkspace?.revision.id == workspace.revision.id,
              workspace.revision.photoIDs.contains(photoID),
              photos.contains(where: { $0.id == photoID }) else { return }
        aiChapterPhotoHandoff = AIChapterPhotoHandoff(journalID: workspace.day.id, revisionID: workspace.revision.id,
            composer: composer, priorPhotoID: selectedPhotoID, priorAITripID: aiTripID)
        selectedPhotoID = photoID
        aiTripID = workspace.day.tripID
        aiSelectedJobID = nil
        navigation = "ai"
    }
    func returnToChapterFromPhoto() {
        guard let handoff = aiChapterPhotoHandoff, journalWorkspace?.day.id == handoff.journalID else {
            aiChapterPhotoHandoff = nil; return
        }
        selectedPhotoID = handoff.priorPhotoID
        aiTripID = handoff.priorAITripID
        aiSelectedJobID = nil
        journalChapterRequestDayID = handoff.journalID
        navigation = "journal"
    }
    func loadAIWorkspace(refreshModels: Bool = false) {
        guard let session else { return }
        perform {
            self.activity = String(localized: "사진 분석 기록 확인 중…")
            self.aiState = try await session.aiPhotoSnapshot()
            self.aiResources = await Task.detached { AIHostResources.current() }.value
            if refreshModels || self.aiModels.isEmpty {
                do { self.aiModels = try await OllamaClient().models().filter(\.isLocalArtifactCandidate) }
                catch { self.aiModels = []; self.aiNotice = String(localized: "Ollama에 연결할 수 없습니다. 실행 상태를 확인한 뒤 모델을 새로고침하세요.") }
            }
            await self.refreshAIInputValidity(session: session)
        }
    }
    func setAIPhotoPolicy(feature: AIFeature, policy: AIPrivacyPolicy, model: String) {
        guard let session else { return }
        perform {
            self.activity = String(localized: "사진 AI 설정 저장 중…")
            if policy != .off {
                let report = try await OllamaClient().inspect(model: model)
                guard report.isOnDeviceCandidate, report.advertisedCapabilities.contains("completion"),
                      feature != .vision || report.advertisedCapabilities.contains("vision") else { throw AIPhotoError.invalidContext }
            }
            _ = try await session.setAIFeaturePolicy(feature: feature, policy: policy, providerID: policy == .off ? nil : "ollama", model: policy == .off ? nil : model,
                maximumOperationMicros: 0, reason: "사용자가 사진 AI 설정에서 선택")
            self.aiState = try await session.aiPhotoSnapshot()
            self.aiNotice = String(localized: "설정을 저장했습니다. 기존 분석과 검토 기록은 유지됩니다.")
        }
    }
    var preferredAIImageSource: AIPhotoImageSource {
        guard let id = selectedPhotoID, snapshot?.unavailablePhotoIDs.contains(id) == true else { return .original }
        return .storedPreview
    }
    func analyzeAIPhoto(forceNew: Bool = false, includeText: Bool? = nil, imageSource: AIPhotoImageSource? = nil) {
        guard let session, let photo = selectedPhoto else { return }
        let source = imageSource ?? preferredAIImageSource
        let includesText = includeText ?? aiIncludesTextTranscription
        guard let policy = aiState?.ledger.policy(for: .vision), policy.policy != .off, let model = policy.model else {
            aiNotice = String(localized: "사진 읽기를 사용하려면 설정에서 로컬 모델과 사용 방식을 선택하세요."); showsAISettings = true; return
        }
        guard policy.policy == .local || policy.policy == .ask else { aiNotice = String(localized: "클라우드 제공자가 연결되어 있지 않습니다."); showsAISettings = true; return }
        perform(cancellable: true) {
            self.activity = String(localized: "분석할 사진과 시간 자료 준비 중…")
            let client = try OllamaClient(), report = try await client.inspect(model: model)
            let input = try await session.prepareAIPhotoInput(photoID: photo.id, tripID: self.aiTripID, imageSource: source)
            let prepared = try includesText
                ? OllamaPhotoAnalysis.prepareScene(input: input, report: report, endpoint: client.endpoint)
                : OllamaPhotoAnalysis.prepareSceneOnly(input: input, report: report, endpoint: client.endpoint)
            let draft = AIPhotoConsentDraft(input: input, prepared: prepared, report: report, sourceResultID: nil, forceNew: forceNew)
            if policy.policy == .ask { self.aiConsentDraft = draft }
            else { try await self.enqueueAIPhotoDraft(draft, session: session, consentID: nil) }
        }
    }
    func correlateAIPhoto() {
        guard let result = aiSelectedResult, let scene = result.scene else { return }
        prepareAIPhotoCorrelation(result: result, scene: scene, forceNew: false)
    }
    private func prepareAIPhotoCorrelation(result: AIPhotoResult, scene: AIVisualScene, forceNew: Bool) {
        guard let session else { return }
        guard let policy = aiState?.ledger.policy(for: .evidenceCorrelation), policy.policy != .off, let model = policy.model else {
            aiNotice = String(localized: "여행 자료 대조를 사용하려면 설정에서 사용 방식을 선택하세요."); showsAISettings = true; return
        }
        guard policy.policy == .local || policy.policy == .ask else { aiNotice = String(localized: "클라우드 제공자가 연결되어 있지 않습니다."); showsAISettings = true; return }
        perform(cancellable: true) {
            self.activity = String(localized: "사진 설명과 여행 자료 대조 준비 중…")
            let input = try await session.aiPhotoInput(jobID: result.jobID), client = try OllamaClient()
            let report = try await client.inspect(model: model)
            let prepared = try OllamaPhotoAnalysis.prepareCorrelation(input: input, scene: scene, report: report, endpoint: client.endpoint)
            let draft = AIPhotoConsentDraft(input: input, prepared: prepared, report: report, sourceResultID: result.id, forceNew: forceNew)
            if policy.policy == .ask { self.aiConsentDraft = draft }
            else { try await self.enqueueAIPhotoDraft(draft, session: session, consentID: nil) }
        }
    }
    func confirmAIPhotoConsent(_ draft: AIPhotoConsentDraft) {
        guard let session else { return }
        perform(cancellable: true) {
            self.activity = String(localized: "이번 요청의 허용 범위 저장 중…")
            let grant = try await session.grantAIConsent(for: draft.prepared.request, expiresAt: Date(timeIntervalSinceNow: 300), maximumCostMicros: 0)
            self.aiConsentDraft = nil
            try await self.enqueueAIPhotoDraft(draft, session: session, consentID: grant.id)
        }
    }
    func enqueueAIPhotoDraft(_ draft: AIPhotoConsentDraft, session: LibrarySession, consentID: UUID?) async throws {
        let job = try await session.enqueueAIPhoto(input: draft.input, prepared: draft.prepared, report: draft.report, sourceResultID: draft.sourceResultID, consentID: consentID, forceNew: draft.forceNew)
        aiSelectedJobID = job.id; aiState = try await session.aiPhotoSnapshot()
        await refreshAIInputValidity(session: session)
        if aiState?.state(for: job.id) == .completed { aiNotice = String(localized: "같은 입력의 저장된 결과를 열었습니다. 새 요청은 보내지 않았습니다."); return }
        try await executeAIPhoto(job, session: session)
    }
    func selectAIPhotoJob(_ id: UUID) {
        guard let session else { return }
        aiNotice = ""
        aiSelectedJobID = id
        perform { await self.refreshAIInputValidity(session: session) }
    }
    private func refreshAIInputValidity(session: LibrarySession) async {
        guard let job = aiSelectedJob else { aiInputIsCurrent = nil; aiInputNotice = ""; return }
        do { try await session.validateCurrentAIPhotoInput(jobID: job.id); aiInputIsCurrent = true; aiInputNotice = "" }
        catch { aiInputIsCurrent = false; aiInputNotice = error.localizedDescription }
    }
    func runQueuedAIPhoto(_ job: AIPhotoJob, executionMode: AIResourceExecutionMode = .automatic) {
        guard let session else { return }
        perform(cancellable: true) { try await self.executeAIPhoto(job, session: session, executionMode: executionMode) }
    }
    func queuedAIBlockReason(_ job: AIPhotoJob, now: Date = Date()) -> String? {
        guard let state = aiState, let policy = state.ledger.policy(for: job.request.feature), policy.policy != .off else { return String(localized: "이 기능은 현재 사용하지 않도록 설정되어 있습니다.") }
        guard let reservation = state.ledger.reservations.first(where: { $0.id == job.reservationID }), reservation.policyRevisionID == policy.id,
              policy.model == job.request.model, policy.providerID == job.request.providerID else { return String(localized: "이 요청을 준비한 뒤 설정이 바뀌었습니다. 새 요청으로 다시 준비하세요.") }
        guard reservation.monthUTC == String(ArchiveTime.utc(now).prefix(7)) else { return String(localized: "이전 달에 준비한 요청입니다. 현재 자료로 새 요청을 준비하세요.") }
        if policy.policy == .ask || policy.policy == .cloud {
            guard let grant = state.ledger.consents.first(where: { $0.id == reservation.consentID }), grant.consent.expiresAt > now else {
                return String(localized: "이번 요청의 허용 시간이 지났습니다. 새 요청에서 범위를 다시 확인하세요.")
            }
        }
        return nil
    }
    func retryAIPhotoJob(_ job: AIPhotoJob) {
        if job.stage == .scene { analyzeAIPhoto(forceNew: true,includeText:job.request.templateVersion != OllamaPhotoAnalysis.sceneOnlyTemplateVersion, imageSource:job.context.imageSource); return }
        guard let id = job.sourceResultID, let result = aiState?.results.first(where: { $0.id == id }), let scene = result.scene else {
            aiNotice = String(localized: "대조할 원래 사진 설명을 찾지 못했습니다. 사진부터 다시 읽어주세요."); return
        }
        if OllamaPhotoAnalysis.isMapPlaceCorrelationTemplate(job.request.templateVersion) {
            retryAIPhotoMapPlaceCorrelation(job,sceneResultID:result.id)
        } else {
            prepareAIPhotoCorrelation(result: result, scene: scene, forceNew: true)
        }
    }
    private func executeAIPhoto(_ job: AIPhotoJob, session: LibrarySession,
                                executionMode: AIResourceExecutionMode = .automatic) async throws {
        aiResources = await Task.detached { AIHostResources.current() }.value
        if aiResources?.admissionFailure(for: .languageModel(fileBytes: UInt64(max(0, job.modelReport.model.size))), executionMode: executionMode) != nil {
            aiNotice = String(localized: "요청을 보내지 않고 대기열에 보관했습니다."); aiState = try await session.aiPhotoSnapshot(); return
        }
        activity = job.stage == .scene ? String(localized: "로컬 모델이 사진을 읽는 중…") : String(localized: "로컬 모델이 여행 자료를 대조하는 중…")
        aiNotice = executionMode == .userAcknowledgedPressure ? String(localized: "이번 요청은 메모리 압력만으로 중단하지 않습니다.") : ""
        do {
            let result = try await session.executeAIPhotoJob(jobID: job.id, client: OllamaClient(), executionMode: executionMode)
            aiState = try await session.aiPhotoSnapshot()
            if result.validationIssue != nil {
                aiNotice = String(localized: "응답을 보관했지만 형식이나 근거를 확인하지 못했습니다. 원문을 확인하세요.")
            } else if AIPhotoText.hasSuggestion(result) {
                aiNotice = String(localized: "분석을 보관했습니다. 내용을 검토한 뒤 설명으로 남겨주세요.")
            } else {
                aiNotice = String(localized: "대조 결과를 보관했습니다. 연결할 후보는 아직 없습니다.")
            }
        } catch let error as AIPhotoError {
            aiState = try await session.aiPhotoSnapshot()
            if case .resourceLimited = error { aiNotice = String(localized: "요청을 보내지 않고 대기열에 보관했습니다."); aiResources = await Task.detached { AIHostResources.current() }.value }
            else { throw error }
        } catch {
            aiState = try? await session.aiPhotoSnapshot(); throw error
        }
    }
    func cancelQueuedAIPhoto(_ job: AIPhotoJob) {
        guard let session else { return }
        perform { try await session.cancelQueuedAIPhotoJob(jobID: job.id); self.aiState = try await session.aiPhotoSnapshot(); self.aiNotice = String(localized: "대기 요청을 취소했습니다.") }
    }
    func editAIPhotoReview(_ result: AIPhotoResult) {
        var suggested = result.scene.map { ([$0.scene] + $0.visibleText).joined(separator: "\n") } ?? result.correlation?.hypotheses.map { "\($0.title)\n\($0.reason)" }.joined(separator: "\n\n") ?? ""
        if let matches = result.correlation?.mapPlaceMatches,
           let job = aiState?.jobs.first(where:{ $0.id == result.jobID }) {
            let text = matches.compactMap { match -> String? in
                guard let place = job.context.mapPlace(for:match.candidateID) else { return nil }
                return String(localized: "지도 장소 후보: \(String(describing: place.name))\n\(String(describing: match.reason))\n\(String(describing: AIPhotoText.uncertainty(match.uncertainty))) · 실제 방문 확정 아님")
            }.joined(separator:"\n\n")
            suggested = [suggested,text].filter { !$0.isEmpty }.joined(separator:"\n\n")
        }
        aiReviewDraft = AIPhotoReviewDraft(result: result, previous: aiState?.reviews.last { $0.resultID == result.id }, suggestedText: suggested)
    }
    func saveAIPhotoReview(_ draft: AIPhotoReviewDraft, decision: AIPhotoReviewRevision.Decision, text: String, reason: String) {
        guard let session else { return }
        perform {
            _ = try await session.reviewAIPhoto(resultID: draft.result.id, decision: decision, text: text, reason: reason)
            try await self.reloadSnapshot(session)
            self.aiState = try await session.aiPhotoSnapshot(); self.aiReviewDraft = nil; self.aiNotice = String(localized: "검토한 설명을 저장했습니다. 원본과 이전 기록은 유지됩니다.")
        }
    }
    func restoreAIPhotoReview(_ review: AIPhotoReviewRevision) {
        guard let session else { return }
        perform {
            _ = try await session.reviewAIPhoto(resultID: review.resultID, decision: review.decision, text: review.text, reason: "이전 검토 복원: \(review.reason)")
            try await self.reloadSnapshot(session)
            self.aiState = try await session.aiPhotoSnapshot()
        }
    }
    func showAIPhotoRaw(_ result: AIPhotoResult) {
        guard let session else { return }
        perform {
            let raw = try await session.aiPhotoRawResponse(resultID: result.id)
            self.aiRawDraft = AIPhotoRawDraft(text: String(data: raw, encoding: .utf8) ?? String(localized: "UTF-8 텍스트가 아닌 응답 · \(String(describing: raw.count))바이트"))
        }
    }
}
