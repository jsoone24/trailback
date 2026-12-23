import Foundation
import JourneyCore

enum ArchiveText {
    /// "사진 1,234장" (`PhotoBrowsing.photoCount`).
    static func photoCount(_ count: Int) -> String { PhotoBrowsing.photoCount(count) }
    /// The photo browser's count line (`PhotoBrowsing.summary`).
    static func browseSummary(photos: Int, files: Int) -> (line: String, help: String) { PhotoBrowsing.summary(photos: photos, files: files) }
    /// The photo search field's prompt; the reviewed descriptions only when the library has some.
    static func photoSearchPrompt(hasReviewedDescriptions: Bool) -> String {
        hasReviewedDescriptions ? String(localized: "파일 이름·카메라·사진 속 장소·검토한 설명 검색") : String(localized: "파일 이름·카메라·사진 속 장소 검색")
    }
    /// The core's words (`PhotoImportText.summary`).
    static func importSummary(_ report: ImportReport) -> String { PhotoImportText.summary(report) }
    /// The proposal retains the original diagnostic for export and comparison.
    static func roadFailure(_ reason: String) -> String {
        if let match = reason.wholeMatch(of: #/([0-9]+) of ([0-9]+) observations have no eligible edge within ([0-9]+) m\. No route is invented across unmatched observations\./#) {
            return String(localized: "위치 기록 \(String(match.2))개 중 \(String(match.1))개를 \(String(match.3))m 안의 길에 연결하지 못했습니다. 이 구간은 미확인입니다.")
        }
        if reason.hasPrefix("No permitted connected network path through these observations,") {
            return String(localized: "선택한 이동 수단으로 기록 지점을 잇는 길이 없거나, 기록이 모두 같은 지점에 연결됐습니다. 도로망 범위와 선택한 위치를 확인하세요.")
        }
        if reason.unicodeScalars.contains(where: { (0xAC00...0xD7A3).contains($0.value) }) {
            return reason
        }
        return String(localized: "이 도로망에서 경로를 계산하지 못했습니다. 이동 수단, 위치 기록과 도로망 범위를 확인하세요.")
    }
    /// Presentation only (`PhotoInfoText.label`, the core's).
    static func label(_ value: String) -> String { PhotoInfoText.label(value) }
    static func transitMode(_ mode: TransitMode) -> String {
        switch mode {
        case .tram: String(localized: "노면전차")
        case .metro: String(localized: "지하철")
        case .rail: String(localized: "철도")
        case .bus: String(localized: "버스")
        case .ferry: String(localized: "페리")
        case .cableCar: String(localized: "케이블카")
        case .gondola: String(localized: "공중 케이블카")
        case .funicular: String(localized: "강삭철도")
        case .trolleybus: String(localized: "트롤리버스")
        case .monorail: String(localized: "모노레일")
        case .unknown: String(localized: "알 수 없음")
        }
    }
    static func routeTitle(_ value: String) -> String {
        let separator = " · "
        var parts = value.components(separatedBy: separator)
        guard parts.count > 1 else { return label(value) }
        let modeIndex = parts[0] == "사용자 핀" ? 1 : 0
        if modeIndex == 1 { parts[0] = String(localized: "사용자 핀") }
        if modeIndex == 1 { parts[0] = String(localized: "사용자 핀") }
        parts[modeIndex] = RoadMode(rawValue: parts[modeIndex]).map(PlannedRouteText.mode) ?? label(parts[modeIndex])
        // A rail access part's saved Korean way ("열차 출발 전 · 도보").
        if let last = parts.indices.last, last != modeIndex, ["도보", "차량"].contains(parts[last]) {
            parts[last] = String(localized: String.LocalizationValue(parts[last]))
        }
        return parts.joined(separator: separator)
    }
    /// A road file's saved title, with the name the app gave an automatic OpenStreetMap area in the reader's language.
    static func datasetTitle(_ value: String) -> String {
        for title in ["OSM 자동 · 거리", "OSM 자동 · 철도·주요 도로", "OSM 자동 · 페리"] where value.hasPrefix(title) {
            return String(localized: String.LocalizationValue(title)) + value.dropFirst(title.count)
        }
        return value
    }
    /// A location record's saved title, with the name the app gave the trip photos' EXIF record
    /// ("여행 사진의 EXIF 위치 · 12장", kept as written) in the reader's language.
    /// The core's words (`TripEditing.evidenceTitle`).
    static func evidenceTitle(_ value: String) -> String { TripEditing.evidenceTitle(value) }
    static func observationOrigin(_ origin: TrackObservation.Origin) -> String {
        switch origin {
        case .recordedTrack: String(localized: "기록된 트랙 위치")
        case .reportedLocation: String(localized: "전달된 위치")
        case .timelineDerived: String(localized: "서비스가 추정한 위치")
        case .photoGPS: String(localized: "사진 EXIF 촬영 위치 · 연속 트랙 아님")
        case .humanPhotoPlace: String(localized: "직접 연결한 사진 장소 · GPS 측정 아님")
        case .reviewedPhotoLocation: String(localized: "검토한 사진 위치 추정 · GPS 측정 아님")
        case .automaticPhotoPlace: String(localized: "앱이 보정한 사진 위치 · 추정, GPS 측정 아님")
        }
    }
    static func timeBasis(_ resolution: CameraClock.Resolution, parameters: ClockParameters?) -> String {
        PhotoInfoText.timeBasis(resolution, parameters: parameters)
    }

}
