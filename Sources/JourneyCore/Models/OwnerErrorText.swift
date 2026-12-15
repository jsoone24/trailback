import Foundation

/// An error as the owner reads it: what happened and what to do next in Korean, with the
/// untranslated technical text kept apart so it can sit behind a disclosure.
public struct OwnerErrorText: Equatable, Sendable {
    /// The one action that can recover from the error, when the app has one.
    public enum Recovery: Equatable, Sendable { case none, openAnotherLibrary, refreshFolders }
    public let message: String
    public let suggestion: String
    public let technical: String?
    public let recovery: Recovery

    /// The message and what to do next, as one alert text.
    public var alertText: String { suggestion.isEmpty ? message : "\(message)\n\n\(suggestion)" }

    public init(_ error: any Error) {
        if let error = error as? LibraryError {
            switch error {
            case .database(let reason):
                (message, technical, recovery) = (String(localized: "보관함 데이터를 처리하지 못했습니다."), reason, .openAnotherLibrary)
                suggestion = String(localized: "드라이브 연결·여유 공간·접근 권한을 확인한 뒤 다시 시도하거나, 다른 위치의 보관함 백업본을 여세요.")
            case .unavailable(let path):
                (message, technical, recovery) = (String(localized: "원본 사진에 연결할 수 없습니다."), path, .refreshFolders)
                suggestion = String(localized: "드라이브를 연결한 뒤 폴더 상태를 새로고침하거나, 원래 사진 폴더를 다시 선택하세요.")
            case .invalidLibrary:
                (message, technical, recovery) = (error.errorDescription ?? String(localized: "보관함을 열지 못했습니다."), nil, .openAnotherLibrary)
                suggestion = String(localized: "지금 열려 있던 보관함은 그대로입니다. 다른 보관함을 고를 수 있습니다.")
            default:
                (message, suggestion, technical, recovery) = (error.errorDescription ?? String(localized: "작업을 완료하지 못했습니다."), "", nil, .none)
            }
            return
        }
        let described = (error as? any LocalizedError)?.errorDescription ?? (error as NSError).localizedDescription
        if Self.isKorean(described) {
            let advice = (error as? any LocalizedError)?.recoverySuggestion ?? ""
            (message, suggestion, technical, recovery) = (described, Self.isKorean(advice) ? advice : "", nil, .none)
            return
        }
        let cocoa = error as NSError
        technical = "\(described) (\(cocoa.domain) \(cocoa.code))"
        recovery = .none
        switch (cocoa.domain, cocoa.code) {
        case (NSCocoaErrorDomain, 4), (NSCocoaErrorDomain, 260), (NSPOSIXErrorDomain, 2):
            (message, suggestion) = (String(localized: "파일이나 폴더를 찾을 수 없습니다."), String(localized: "드라이브가 연결되어 있는지, 파일을 옮기거나 지우지 않았는지 확인한 뒤 다시 시도하세요."))
        case (NSCocoaErrorDomain, 257), (NSCocoaErrorDomain, 513), (NSPOSIXErrorDomain, 1), (NSPOSIXErrorDomain, 13):
            (message, suggestion) = (String(localized: "파일에 접근할 권한이 없습니다."), String(localized: "Finder에서 접근 권한을 확인하거나 폴더를 다시 선택해 Trailback에 허용하세요."))
        case (NSCocoaErrorDomain, 640), (NSPOSIXErrorDomain, 28):
            (message, suggestion) = (String(localized: "저장할 공간이 부족합니다."), String(localized: "드라이브의 여유 공간을 늘린 뒤 다시 시도하세요."))
        case (NSCocoaErrorDomain, 642), (NSPOSIXErrorDomain, 30):
            (message, suggestion) = (String(localized: "이 위치에는 쓸 수 없습니다."), String(localized: "읽기 전용이 아닌 다른 위치를 고르세요."))
        case (NSURLErrorDomain, _):
            (message, suggestion) = (String(localized: "네트워크에 연결하지 못했습니다."), String(localized: "인터넷 연결을 확인한 뒤 다시 시도하세요. 저장된 기록은 그대로입니다."))
        default:
            (message, suggestion) = (String(localized: "작업 중 문제가 생겼습니다."), String(localized: "다시 시도하세요. 이미 저장된 기록과 원본 사진은 그대로입니다."))
        }
    }

    static func isKorean(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
    }
}
