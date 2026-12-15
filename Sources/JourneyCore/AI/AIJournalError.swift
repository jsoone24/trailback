import Foundation

public enum AIJournalError: Error, LocalizedError, Sendable {
    case invalidScope(String), staleInput, invalidResponse, resourceLimited(String)
    public var errorDescription: String? {
        switch self {
        case .invalidScope(let reason): reason
        case .staleInput: String(localized: "하루 기록이나 선택한 자료가 바뀌었습니다. 현재 내용으로 새 제안을 준비하세요.")
        case .invalidResponse: String(localized: "응답 형식이나 출처를 확인하지 못했습니다. 보관한 원문을 확인하세요.")
        case .resourceLimited(let reason): String(localized: "실행 여유를 확인하지 못해 대기합니다. \(String(describing: reason))")
        }
    }
}
