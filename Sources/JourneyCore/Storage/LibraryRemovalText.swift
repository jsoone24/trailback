import Foundation

/// The question asked before a trip is deleted or a photo folder is taken out of the library, the same on
/// every screen: its title, what it changes for the owner, and the button that goes ahead.
public enum LibraryRemovalText {
    public struct Question: Equatable, Sendable {
        public let title: String
        public let message: String
        public let action: String
    }

    public static func trip(_ trip: TravelTrip) -> Question {
        Question(title: String(localized: "‘\(String(describing: trip.title))’ 여행을 삭제할까요?"),
            message: String(localized: "여행 목록에서 사라지고, 이 여행의 지도와 하루 기록도 더 이상 보이지 않습니다. ")
                + String(localized: "사진 \(String(describing: TripStatistics.grouped(trip.photoIDs.count)))장은 보관함에 그대로 남고, 사진 원본도 바뀌지 않습니다. ")
                + String(localized: "삭제하기 전에 보관함 사본을 만들어 14일 동안 보관합니다."),
            action: String(localized: "여행 삭제"))
    }

    /// `watched`: new photos of the folder are added by themselves now, which stops.
    public static func folder(_ name: String, sourceID: UUID, photos: [PhotoRecord], trips: [TripRevision], watched: Bool) -> Question {
        let leaving = Set(photos.filter { $0.sourceID == sourceID }.map(\.id))
        let tripCount = trips.filter { !leaving.isDisjoint(with: $0.trip.photoIDs) }.count
        let leavingCount = TripStatistics.grouped(leaving.count)
        var message = (tripCount > 0
            ? String(localized: "이 폴더의 사진 \(String(describing: leavingCount))장이 보관함과 여행 \(String(describing: tripCount))개, 그 하루 기록에서 빠지고 보관함에 저장된 미리보기도 지워집니다. ")
            : String(localized: "이 폴더의 사진 \(String(describing: leavingCount))장이 보관함에서 빠지고 보관함에 저장된 미리보기도 지워집니다. "))
            + (tripCount > 0 ? String(localized: "하루 기록의 글과 폴더 안의 사진 원본은 그대로 남습니다. ") : String(localized: "폴더 안의 사진 원본은 그대로 남습니다. "))
            // Photo ids are not kept: a folder added again comes in as new photos.
            + String(localized: "폴더를 다시 추가하면 사진은 새 사진으로 들어오고, 여행·하루 기록과 사진 시간·위치 보정은 돌아오지 않습니다. ")
        if watched { message += String(localized: "새 사진 자동 추가도 꺼집니다. ") }
        message += String(localized: "빼기 전에 보관함 사본을 만들어 14일 동안 보관합니다.")
        return Question(title: String(localized: "‘\(String(describing: name))’ 폴더를 보관함에서 뺄까요?"),
                        message: message, action: String(localized: "보관함에서 빼기"))
    }
}
