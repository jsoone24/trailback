import Foundation

public enum LibraryError: LocalizedError {
    case invalidLibrary(String)
    case unsafePath(String)
    case unavailable(String)
    case database(String)
    case decode(String)
    case sourceRelink(String)
    case noSupportingTrack
    case temporal(String)
    case exportDestination(String)

    public var errorDescription: String? {
        switch self {
        case .invalidLibrary(let reason): String(localized: "보관함 작업을 완료하지 못했습니다. \(String(describing: reason))")
        case .unsafePath(let path): String(localized: "허용된 사진 폴더 밖의 경로는 사용할 수 없습니다: \(String(describing: path))")
        case .unavailable(let path): String(localized: "원본에 연결할 수 없습니다: \(String(describing: path)). 드라이브를 연결하거나 원래 사진 폴더를 다시 선택하세요.")
        case .database(let reason): String(localized: "보관함 데이터를 처리하지 못했습니다. 드라이브 연결·여유 공간·접근 권한을 확인하거나 다른 위치의 보관함 백업본을 열어주세요.\n\n기술 정보: \(String(describing: reason))")
        case .exportDestination(let reason): reason
        case .noSupportingTrack: String(localized: "보정한 촬영 시각 앞뒤에 시간 간격과 속도 조건을 만족하는 위치 기록이 없습니다. 사진 위치는 미확인으로 둡니다.")
        case .temporal(let reason): String(localized: "시간·위치 자료를 처리하지 못했습니다. \(String(describing: AppLanguage.shown(reason)))")
        case .sourceRelink(let reason): String(localized: "사진 폴더를 다시 연결하지 못했습니다. \(String(describing: reason))")
        #if canImport(Darwin)
        case .decode(let filename): String(localized: "\(String(describing: filename)) 사진을 macOS에서 읽지 못했습니다. 사진 내보내기가 끝난 뒤 다시 시도하거나 지원하는 파일 형식인지 확인하세요.")
        #else
        case .decode(let filename): String(localized: "\(String(describing: filename)) 사진을 읽지 못했습니다. 사진 내보내기가 끝난 뒤 다시 시도하거나 지원하는 파일 형식인지 확인하세요.")
        #endif
        }
    }
}
