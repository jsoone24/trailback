import Foundation
import JourneyCore

extension PhotoOCRController {
    func enqueueAndExecute(token: UUID, consentID: UUID?, forceNew: Bool) async throws {
        guard let input else { throw NativeOCRError.invalidInput }
        try ensure(token)
        let job = try await session.enqueueNativeOCR(input, consentID: consentID, forceNew: forceNew)
        do { try ensure(token) }
        catch { try? await session.cancelNativeOCR(jobID: job.id); throw error }
        ownedJob = job
        let state = try await session.nativeOCRSnapshot(); try ensure(token)
        if state.state(for: job.id) == .completed {
            let saved = try await session.validatedNativeOCRResult(jobID: job.id)
            try ensure(token); result = saved; phase = .idle; ownedJob = nil
            notice = String(localized: "보관한 글자 대조를 열었습니다. 새로 실행하지 않았습니다.")
        } else { try await execute(job, token: token) }
    }
    func execute(_ job: NativeOCRJob, token: UUID) async throws {
        try ensure(token); phase = .running; notice = String(localized: "이 Mac에서 보관한 이미지의 글자를 대조하고 있습니다…")
        let saved = try await session.executeNativeOCR(jobID: job.id)
        try ensure(token); result = saved; ownedJob = nil; phase = .idle; error = ""
        historyState = saved.reading.failure == nil ? .completed : .failed
        notice = String(localized: "글자 대조를 보관했습니다. 원래 모델 응답과 내 설명은 바꾸지 않았습니다.")
    }
}
