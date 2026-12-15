import Foundation
import JourneyCore

enum JournalRouteText {
    @MainActor static func localRange(_ route: JournalRouteSource, day: JournalDay) -> String {
        let startZone = day.displayTimeZoneID(at: route.start), endZone = day.displayTimeZoneID(at: route.end)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: startZone) ?? .gmt
        if startZone == endZone, calendar.isDate(route.start, inSameDayAs: route.end),
           calendar.timeZone.secondsFromGMT(for: route.start) == calendar.timeZone.secondsFromGMT(for: route.end) {
            func clock(_ date: Date) -> String {
                let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
                return String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
            }
            return clock(route.start) + "–" + clock(route.end)
        }
        return ArchiveTime.local(route.start, zoneID: startZone) + " → " + ArchiveTime.local(route.end, zoneID: endZone)
    }

    static func basis(_ source: JournalRouteSource) -> String {
        let observed = source.parts.filter { $0.state == .observed && ($0.geometry?.count ?? 0) >= 2 }.count
        let inferred = source.parts.filter { $0.state == .inferred && ($0.geometry?.count ?? 0) >= 2 }.count
        let unknown = source.parts.count - observed - inferred
        let greatCircle = source.kind == .flight && source.parts.contains {
            $0.notes.contains(FlightGeometry.Kind.greatCircleFallback.rawValue)
        }
        var values: [String] = []
        if observed > 0 { values.append(String(localized: "위치 샘플 \(String(describing: observed))구간")) }
        if inferred > 0 { values.append(greatCircle ? String(localized: "대권 추정선 \(String(describing: inferred))구간") : String(localized: "추정 경로 \(String(describing: inferred))구간")) }
        if unknown > 0 { values.append(String(localized: "경로 미확인 \(String(describing: unknown))구간")) }
        if values.isEmpty { values.append(String(localized: "경로 형상 미확인")) }
        if source.kind == .flight { values.append(String(localized: "항공 연관은 추정")) }
        return values.joined(separator: " · ")
    }

    static func title(_ source: JournalRouteSource) -> String {
        switch source.kind {
        case .road: String(localized: "\(String(describing: mode(source.parts.first?.mode ?? ""))) 후보")
        case .transit: String(localized: "대중교통 후보 · \(String(describing: source.title))")
        case .flight: String(localized: "항공 후보 · \(String(describing: source.title))")
        case .transportNetwork: String(localized: "선로·항로 후보 · \(String(describing: source.title))")
        case .pinnedConstraint: source.ownerRouteID != nil ? (source.title == "직접 그린 경로" ? String(localized: "직접 그린 경로") : source.title) : String(localized: "핀으로 수정한 \(String(describing: mode(source.parts.first?.mode ?? ""))) 경로")
        }
    }
    static func mode(_ value: String) -> String {
        switch value.lowercased() {
        case "walking": String(localized: "걷기"); case "cycling": String(localized: "자전거"); case "driving": String(localized: "차량")
        case "rail", "rail / transit": String(localized: "기차·지하철"); case "road vehicle": String(localized: "차량"); case "bus": String(localized: "버스"); case "tram": String(localized: "트램"); case "metro": String(localized: "지하철")
        case "excursion boat": String(localized: "유람선"); case "ferry": String(localized: "배"); case "flight": String(localized: "비행기"); default: String(localized: "이동 경로")
        }
    }
}
