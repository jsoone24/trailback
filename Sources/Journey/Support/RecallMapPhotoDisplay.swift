import Foundation

/// How a trip map shows its photos. One key per map, chosen in 지도 표시 ▸ 사진 표시 and in Settings ▸ 지도.
enum RecallMapPhotoDisplay: String, CaseIterable {
  case hidden, groups, groupsAndDots, thumbnails
  var title: String {
    switch self {
    case .hidden: String(localized: "사진 숨김")
    case .groups: String(localized: "묶음 아이콘")
    case .groupsAndDots: String(localized: "묶음 아이콘과 사진 점")
    case .thumbnails: String(localized: "사진 썸네일")
    }
  }
  /// A group stands as a small camera icon with its photos listed on hover.
  var showsGroupIcons: Bool { self == .groups || self == .groupsAndDots }
  /// Every photo of a shown group is a small dot where the map stands it.
  var showsDots: Bool { self == .groupsAndDots }

  /// The choices a map offers: the whole-trip map draws no photo dots, so it leaves that one out.
  static func offered(overview: Bool) -> [Self] { overview ? allCases.filter { $0 != .groupsAndDots } : allCases }
  /// The choice as a map shows it: on the whole-trip map the dots choice is the icons alone.
  func shown(overview: Bool) -> Self { overview && self == .groupsAndDots ? .groups : self }

  static let standard = RecallMapPhotoDisplay.groupsAndDots
  /// A stored choice, read from the values earlier versions saved ("dots" was the camera icon alone).
  init(stored: String?) {
    switch stored {
    case "dots"?: self = .standard
    case let raw?: self = RecallMapPhotoDisplay(rawValue: raw) ?? .standard
    case nil: self = .standard
    }
  }
}
