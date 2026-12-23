import Foundation

public enum PlannedRouteText {
    public static func mode(_ value: RoadMode) -> String {
        switch value { case .walking: String(localized: "도보"); case .cycling: String(localized: "자전거"); case .driving: String(localized: "차량") }
    }
    public static func duration(_ value: PlannedRouteDuration) -> String {
        guard value.minimumSeconds.isFinite, value.maximumSeconds.isFinite,
              value.minimumSeconds >= 0, value.maximumSeconds >= value.minimumSeconds,
              value.maximumSeconds < Double(Int.max / 60) else { return String(localized: "시간 범위 확인 필요") }
        let lower = max(1, Int((value.minimumSeconds / 60).rounded(.down)))
        let upper = max(lower, Int((value.maximumSeconds / 60).rounded(.up)))
        return lower == upper ? String(localized: "약 \(String(describing: lower))분") : String(localized: "약 \(String(describing: lower))~\(String(describing: upper))분")
    }
    public static func distance(_ meters: Double) -> String {
        guard meters.isFinite, meters >= 0 else { return String(localized: "거리 확인 필요") }
        return meters >= 1000 ? String(format: "%.1fkm", meters / 1000) : String(format: "%.0fm", meters)
    }
}
