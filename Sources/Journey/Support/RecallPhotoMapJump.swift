import Foundation
import JourneyCore

/// 지도에서 보기 on a photo of the itinerary: which photos carry the button, and where the map goes.
/// The same answer for the button, the right-click item and the map, so a button that is offered
/// always has somewhere to go.
enum RecallPhotoMapJump {
    static let title = String(localized: "지도에서 보기")
    /// Where a photo is shown in the itinerary.
    enum Slot {
        /// The photo shown large, which always has room for the button.
        case large
        /// A thumbnail of the strip or the open grid, which shows the button under the pointer only.
        case thumbnail
    }
    enum Presence: Equatable {
        case hidden
        case enabled
        /// Shown but unavailable: nothing places the photo, and the tooltip says so.
        case unavailable
    }
    /// Where the map goes for a photo, which is where the map draws it: where the app or the owner
    /// placed it, else on the drawn road its record was moved onto (`adjusted`), else where the photo
    /// itself records. Nil when nothing places it; a 0°, 0° record is no position.
    static func target(recorded: GeoCoordinate?, estimate: GeoCoordinate?, adjusted: GeoCoordinate? = nil) -> GeoCoordinate? {
        estimate ?? recorded.flatMap { $0.isNullIsland ? nil : adjusted ?? $0 }
    }
    /// Metres around the photo the map frames: its surroundings on the day map, a little more on the
    /// whole-trip map.
    static func radius(overview: Bool) -> Double { overview ? 600 : 250 }
    /// For a photo the map stands on its road `movedMeters` from where it was recorded: close enough
    /// that the recorded position reads beside the icon, never wider than for any other photo.
    static func radius(overview: Bool, movedMeters: Double?) -> Double {
        guard let movedMeters, movedMeters > 0 else { return radius(overview: overview) }
        return min(radius(overview: overview), max(30, movedMeters * 3))
    }
    /// A large photo always carries the button, unavailable when nothing places the photo. A thumbnail
    /// carries it under the pointer and only when it leads somewhere, so the strip stays quiet.
    static func presence(_ slot: Slot, located: Bool, hovering: Bool) -> Presence {
        switch slot {
        case .large: located ? .enabled : .unavailable
        case .thumbnail: located && hovering ? .enabled : .hidden
        }
    }
    static func help(located: Bool) -> String {
        located ? String(localized: "지도에서 보기 · 하루 지도에서 이 사진을 찍은 곳을 확대해 봅니다") : String(localized: "위치를 알 수 없는 사진이라 지도에 표시할 수 없습니다")
    }
}
