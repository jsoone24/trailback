import Foundation

public enum LocalSemanticError: Error, LocalizedError, Equatable, Sendable {
    case unavailable, invalidText, invalidVector, incompatibleVectors, invalidScope, invalidResponse, staleInput, promptTooLarge

    public var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "이 Mac에서 요청한 로컬 검색 모델이나 문장 임베딩을 사용할 수 없습니다.")
        case .invalidText: String(localized: "검색 문장의 언어·길이 또는 검토한 설명을 확인하세요. 긴 검색어는 짧게 줄여 다시 시도하세요.")
        case .invalidVector: String(localized: "문장 벡터의 크기나 값을 확인하지 못했습니다.")
        case .incompatibleVectors: String(localized: "서로 다른 언어·버전·크기의 문장 벡터를 비교할 수 없습니다.")
        case .invalidScope: String(localized: "검색 후보나 결과 범위가 올바르지 않습니다.")
        case .invalidResponse: String(localized: "로컬 검색 응답이 준비한 형식이나 범위와 일치하지 않습니다.")
        case .staleInput: String(localized: "사진 설명이 바뀌었거나 제외되었습니다. 현재 설명으로 다시 준비하세요.")
        case .promptTooLarge: String(localized: "한 번에 대조할 설명이 깁니다. 나눠 준비하거나 문구 검색을 이용하세요.")
        }
    }
}
