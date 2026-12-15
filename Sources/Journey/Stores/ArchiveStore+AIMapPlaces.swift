import Foundation
import JourneyCore

extension ArchiveStore {
    func compareAIPhotoMapPlaces(sceneResultID: UUID, candidates: [PhotoMapPlaceReference]) {
        guard let photoID = selectedPhotoID, !candidates.isEmpty else { return }
        prepareAIPhotoMapPlaces(photoID:photoID,tripID:aiTripID,candidates:candidates,sceneResultID:sceneResultID,forceNew:false)
    }

    func retryAIPhotoMapPlaceCorrelation(_ job: AIPhotoJob, sceneResultID: UUID) {
        guard job.context.photoID == selectedPhotoID, let candidates = job.context.mapPlaceCandidates else { return }
        prepareAIPhotoMapPlaces(photoID:job.context.photoID,tripID:job.context.trip?.id,candidates:candidates,sceneResultID:sceneResultID,forceNew:true)
    }

    private func prepareAIPhotoMapPlaces(photoID: UUID, tripID: UUID?, candidates: [PhotoMapPlaceReference], sceneResultID: UUID, forceNew: Bool) {
        guard let session else { return }
        guard let policy = aiState?.ledger.policy(for:.evidenceCorrelation), policy.policy != .off, let model = policy.model else {
            aiNotice = String(localized: "지도 장소 대조를 사용하려면 설정에서 여행 자료 대조의 사용 방식을 선택하세요.")
            showsAISettings = true; return
        }
        guard policy.policy == .local || policy.policy == .ask else {
            aiNotice = String(localized: "클라우드 제공자가 연결되어 있지 않습니다."); showsAISettings = true; return
        }
        perform(cancellable:true) {
            self.activity = String(localized: "사진 설명과 지도 장소 후보 대조 준비 중…")
            let client = try OllamaClient(), report = try await client.inspect(model:model)
            guard let result = self.aiState?.results.first(where: { $0.id == sceneResultID }),
                  let parent = self.aiState?.jobs.first(where: { $0.id == result.jobID }) else { throw AIPhotoError.invalidContext }
            let input = try await session.prepareAIPhotoInput(photoID:photoID,tripID:tripID,mapPlaceCandidates:candidates,imageSource:parent.context.imageSource)
            let prepared = try await session.prepareAIPhotoMapPlaceCorrelation(input:input,sceneResultID:sceneResultID,report:report,endpoint:client.endpoint)
            let draft = AIPhotoConsentDraft(input:input,prepared:prepared,report:report,sourceResultID:sceneResultID,forceNew:forceNew)
            if policy.policy == .ask { self.aiConsentDraft = draft }
            else { try await self.enqueueAIPhotoDraft(draft,session:session,consentID:nil) }
        }
    }
}
