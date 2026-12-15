import JourneyCore

enum AIPhotoText {
    static func hasSuggestion(_ result: AIPhotoResult) -> Bool {
        if result.scene != nil { return true }
        guard let correlation = result.correlation else { return false }
        return !correlation.hypotheses.isEmpty || !(correlation.mapPlaceMatches ?? []).isEmpty
    }

    static func policy(_ value: AIPrivacyPolicy?) -> String {
        switch value { case .local: String(localized: "기기 내에서"); case .ask: String(localized: "매번 확인"); case .cloud: String(localized: "클라우드"); case .off: String(localized: "사용 안 함"); case nil: String(localized: "설정 전") }
    }
    static func stage(_ value: AIPhotoAnalysisStage, templateVersion:String? = nil) -> String {
        if value == .correlation { return OllamaPhotoAnalysis.isMapPlaceCorrelationTemplate(templateVersion) ? String(localized: "지도 장소 후보 대조") : String(localized: "여행 자료 대조") }
        guard let templateVersion else { return String(localized: "사진 내용 읽기") }
        return templateVersion == OllamaPhotoAnalysis.sceneOnlyTemplateVersion ? String(localized: "장면 읽기 · 글자 전사 제외") : String(localized: "장면·글자 읽기")
    }
    static func uncertainty(_ value: AIPhotoCorrelation.Hypothesis.Uncertainty) -> String {
        switch value { case .tentative: String(localized: "추가 확인 필요"); case .plausible: String(localized: "가능성 있는 추정"); case .conflicting: String(localized: "서로 맞지 않는 근거") }
    }
    static func state(_ value: AIPhotoSnapshot.State?) -> String {
        switch value { case .queued: String(localized: "대기"); case .completed: String(localized: "결과 보관됨"); case .failed: String(localized: "결과 확인 필요"); case .cancelled: String(localized: "취소됨"); case .uncertain: String(localized: "전송 후 결과 미확인"); case nil: String(localized: "기록 없음") }
    }
    static func pressure(_ value: AIHostMemoryPressure) -> String {
        switch value { case .normal: String(localized: "정상"); case .warning: String(localized: "경고"); case .critical: String(localized: "높음"); case .unavailable: String(localized: "ai.pressure.unknown", defaultValue: "미확인") }
    }
    static func review(_ value: AIPhotoReviewRevision.Decision) -> String {
        switch value { case .keep: String(localized: "설명으로 남김"); case .edit: String(localized: "고쳐서 남김"); case .dismiss: String(localized: "제외") }
    }
}
