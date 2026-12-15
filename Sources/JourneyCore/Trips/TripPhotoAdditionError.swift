import Foundation

public enum TripPhotoAdditionError: LocalizedError, Equatable, Sendable {
    case tripChanged, selectionChanged, tripNotFound
    public var errorDescription: String? {
        switch self {
        case .tripChanged: String(localized: "여행 정보가 바뀌었습니다. ‘사진 다시 확인’으로 현재 여행을 확인해 주세요.")
        case .selectionChanged: String(localized: "선택한 사진의 촬영 시각이나 포함 여부가 바뀌었습니다. ‘사진 다시 확인’ 후 추가할 사진을 골라주세요.")
        case .tripNotFound: String(localized: "사진을 추가할 여행을 찾을 수 없습니다. 여행 목록에서 다시 선택하세요.")
        }
    }
}
