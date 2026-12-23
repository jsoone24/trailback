import Foundation
import JourneyCore

/// The line a day with nothing written yet shows at its top, made of that day's facts alone.
public enum RecallDayInvitation {
    public static func text(from first: String?, to last: String?, photos: Int) -> String {
        var parts: [String] = []
        if let first, let last, first != last { parts.append(String(localized: "\(String(describing: first))에서 시작해 \(String(describing: last))까지")) }
        else if let place = first ?? last { parts.append(place) }
        if photos > 0 { parts.append(AppLanguage.photos(photos, prefixed: true)) }
        parts.append(String(localized: "이날의 기록을 적어 보세요"))
        return parts.joined(separator: " · ")
    }
}
