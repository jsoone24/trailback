import SwiftUI
import JourneyCore

@MainActor @Observable
final class PhotoOCRController {
    enum Phase { case idle, preparing, confirming, running, blocked, failed }
    enum Source { case scene(UUID), photo(UUID, AIPhotoImageSource) }
    @ObservationIgnored let session: LibrarySession
    @ObservationIgnored let source: Source
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var generation = UUID()
    @ObservationIgnored var ownedJob: NativeOCRJob?
    var phase = Phase.idle
    var policy: AIFeaturePolicyRevision?
    var choice = AIPrivacyPolicy.off
    var settingsExpanded = false
    var input: NativeOCRInput?
    var result: NativeOCRResult?
    var historyState: AIPhotoSnapshot.State?
    var notice = ""
    var error = ""
    var isWorking: Bool { phase == .preparing || phase == .running }
    var canExecute: Bool { policy?.policy == .local || policy?.policy == .ask }

    init(session: LibrarySession, source: Source) { self.session = session; self.source = source }

    func cancel(userInitiated: Bool = true) {
        generation = UUID(); task?.cancel(); task = nil
        if let job = ownedJob { Task { try? await session.cancelNativeOCR(jobID: job.id) } }
        ownedJob = nil; input = nil; phase = .idle; error = ""
        notice = userInitiated ? String(localized: "중단했습니다. 실행이 시작된 기록은 자동으로 다시 처리하지 않습니다.") : ""
    }
    func ensure(_ token: UUID) throws {
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
    }
    func load() async {
        let token = generation
        result = nil
        do {
            let state = try await session.nativeOCRSnapshot()
            try ensure(token)
            policy = state.ledger.policy(for: .ocr); choice = canExecute ? (policy?.policy ?? .off) : .off
            let jobs = state.jobs.filter { job in
                switch source {
                case .scene(let id): job.scope.sourceResultID == id
                case .photo(let id, let image): job.scope.sourceResultID == nil && job.scope.photoID == id && (job.scope.storedPreviewSHA256 != nil) == (image == .storedPreview)
                }
            }
            historyState = jobs.last.flatMap { state.state(for: $0.id) }
            if let saved = jobs.last(where: { state.state(for: $0.id) == .completed || state.state(for: $0.id) == .failed }) {
                let value = try await session.validatedNativeOCRResult(jobID: saved.id)
                try ensure(token); result = value
            }
        } catch { finish(error, token: token) }
    }
    func applyPolicy() {
        guard !isWorking else { return }
        let selected = choice
        cancel(userInitiated: false); let token = generation; phase = .preparing
        task = Task {
            defer { if generation == token { task = nil } }
            do {
                let savedPolicy = try await session.setAIFeaturePolicy(feature: .ocr, policy: selected,
                    providerID: selected == .off ? nil : "apple-vision", model: selected == .off ? nil : "VNRecognizeTextRequest",
                    maximumOperationMicros: 0, reason: "사용자가 사진 글자 대조에서 선택")
                try ensure(token); policy = savedPolicy; phase = .idle; settingsExpanded = false
                notice = selected == .off ? String(localized: "새 글자 대조는 실행하지 않습니다. 보관한 결과는 볼 수 있습니다.") : String(localized: "사용 방식을 저장했습니다. 글자 대조 버튼으로 시작하세요.")
            } catch { finish(error, token: token) }
        }
    }
    func begin(forceNew: Bool = false) {
        guard !isWorking, canExecute else { settingsExpanded = true; return }
        let prior = ownedJob
        cancel(userInitiated: false); let token = generation; phase = .preparing; notice = String(localized: "보관한 분석 이미지 확인 중…")
        task = Task {
            defer { if generation == token { task = nil } }
            do {
                if let prior { try? await session.cancelNativeOCR(jobID: prior.id) }
                try ensure(token)
                let prepared: NativeOCRInput
                switch source {
                case .scene(let id): prepared = try await session.prepareNativeOCR(resultID: id)
                case .photo(let id, let image): prepared = try await session.prepareNativeOCR(photoID: id, imageSource: image)
                }
                try ensure(token); result = nil; input = prepared
                let state = try await session.nativeOCRSnapshot(); try ensure(token)
                policy = state.ledger.policy(for: .ocr)
                guard canExecute else { throw AIPrivacyError.disabled }
                if !forceNew, let saved = state.jobs.last(where: { $0.request.fingerprint == prepared.request.fingerprint && state.state(for: $0.id) == .completed }) {
                    let value = try await session.validatedNativeOCRResult(jobID: saved.id)
                    try ensure(token); result = value; phase = .idle; notice = String(localized: "보관한 글자 대조를 열었습니다. 새로 실행하지 않았습니다."); return
                }
                if policy?.policy == .ask { phase = .confirming; notice = String(localized: "이번 한 장의 사용 범위를 확인하세요.") }
                else { try await enqueueAndExecute(token: token, consentID: nil, forceNew: forceNew) }
            } catch { finish(error, token: token) }
        }
    }
    func confirm() {
        guard phase == .confirming, let input else { return }
        let token = generation; phase = .preparing
        task = Task {
            defer { if generation == token { task = nil } }
            do {
                let grant = try await session.grantAIConsent(for: input.request, expiresAt: Date(timeIntervalSinceNow: 300), maximumCostMicros: 0)
                try ensure(token)
                try await enqueueAndExecute(token: token, consentID: grant.id, forceNew: true)
            } catch { finish(error, token: token) }
        }
    }
    func resume() {
        guard phase == .blocked, let job = ownedJob else { return }
        let token = generation; phase = .running; error = ""
        task = Task {
            defer { if generation == token { task = nil } }
            do { try await execute(job, token: token) } catch { finish(error, token: token) }
        }
    }
    func finish(_ failure: Error, token: UUID) {
        guard generation == token else { return }
        if failure is CancellationError { phase = .idle; notice = String(localized: "글자 대조를 중단했습니다."); return }
        if case NativeOCRError.resourceLimited(let reason) = failure {
            phase = .blocked; error = reason; notice = String(localized: "아직 실행하지 않았습니다. 실행 조건을 다시 확인하거나 대기를 취소하세요.")
        } else { phase = .failed; error = failure.localizedDescription; notice = String(localized: "자동으로 다시 실행하지 않습니다. 사진을 직접 확인하거나 새 요청으로 대조하세요.") }
    }
}
