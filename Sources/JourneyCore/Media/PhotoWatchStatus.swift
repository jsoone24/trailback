import Foundation

/// What 새 사진 자동 추가 says about one photo folder (the sidebar's status line and its detail).
public struct PhotoWatchStatus: Equatable, Sendable {
    public enum Phase: String, Sendable { case off, starting, waiting, reading, paused, needsFolder }
    public var label: String {
        switch phase {
        case .off: String(localized: "자동 추가 꺼짐")
        case .starting: String(localized: "폴더 확인 중…")
        case .waiting: pending > 0 ? String(localized: "파일 \(String(describing: pending))개 확인 대기") : String(localized: "자동 추가 켜짐")
        case .reading: String(localized: "새 사진 확인 중…")
        case .paused: String(localized: "자동 추가 대기 중")
        case .needsFolder: String(localized: "자동 추가 확인 필요")
        }
    }
    public var phase: Phase = .off
    public var pending = 0
    public var added = 0
    public var message = String(localized: "앱이 열려 있는 동안 새 사진을 자동으로 추가할 수 있습니다.")
    public var result = ""
    public var hasReport = false
    public init() {}
}
