import Foundation

struct PhotoWatchStatus: Equatable {
    enum Phase { case off, starting, waiting, reading, paused, needsFolder }
    var label: String {
        switch phase {
        case .off: String(localized: "자동 추가 꺼짐")
        case .starting: String(localized: "폴더 확인 중…")
        case .waiting: pending > 0 ? String(localized: "파일 \(String(describing: pending))개 확인 대기") : String(localized: "자동 추가 켜짐")
        case .reading: String(localized: "새 사진 확인 중…")
        case .paused: String(localized: "자동 추가 대기 중")
        case .needsFolder: String(localized: "자동 추가 확인 필요")
        }
    }
    var phase: Phase = .off
    var pending = 0
    var added = 0
    var message = String(localized: "앱이 열려 있는 동안 새 사진을 자동으로 추가할 수 있습니다.")
    var result = ""
    var hasReport = false
}
