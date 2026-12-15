import Foundation

public enum NativeOCRError: LocalizedError, Equatable, Sendable {
    case invalidInput, unavailable(String), resourceLimited(String)
    public var errorDescription: String? {
        switch self {
        case .invalidInput: String(localized: "문자를 대조할 사진과 분석 기록을 다시 확인하세요.")
        case .unavailable(let reason): String(localized: "이 Mac에서 글자를 대조하지 못했습니다. \(String(describing: reason))")
        case .resourceLimited(let reason): String(localized: "글자 대조를 대기합니다. \(String(describing: reason))")
        }
    }
}
