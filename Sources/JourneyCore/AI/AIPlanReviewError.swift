import Foundation

public enum AIPlanReviewError: Error, LocalizedError, Sendable {
    case invalidScope(String), staleInput, invalidResponse, resourceLimited(String)
    public var errorDescription: String? {
        switch self {
        case .invalidScope(let reason): reason
        case .staleInput: String(localized: "계획이나 선택한 자료가 바뀌었습니다. 현재 내용으로 새 검토를 준비하세요.")
        case .invalidResponse: String(localized: "모델의 응답 형식이나 출처가 맞지 않습니다. 보관한 원문을 확인하세요.")
        case .resourceLimited(let reason): String(localized: "실행 조건 때문에 검토 요청을 대기합니다. \(String(describing: reason))")
        }
    }
}
