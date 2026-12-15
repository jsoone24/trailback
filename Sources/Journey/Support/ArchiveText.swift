import Foundation
import JourneyCore

enum ArchiveText {
    /// "사진 1,234장".
    static func photoCount(_ count: Int) -> String { AppLanguage.photos(TripStatistics.grouped(count), prefixed: true) }
    /// The photo browser's count line: photos as shown, RAW+JPEG once. The linked files are counted
    /// behind the line.
    static func browseSummary(photos: Int, files: Int) -> (line: String, help: String) {
        (photoCount(photos), String(localized: "연결된 파일 \(String(describing: TripStatistics.grouped(files)))개 · 원본은 원래 폴더에 그대로 둡니다"))
    }
    /// The photo search field's prompt; the reviewed descriptions only when the library has some.
    static func photoSearchPrompt(hasReviewedDescriptions: Bool) -> String {
        hasReviewedDescriptions ? String(localized: "파일 이름·카메라·사진 속 장소·검토한 설명 검색") : String(localized: "파일 이름·카메라·사진 속 장소 검색")
    }
    static func importSummary(_ report: ImportReport) -> String {
        String(localized: "추가 \(String(describing: report.imported)) · 유지 \(String(describing: report.unchanged)) · 보류 \(String(describing: report.deferred)) · 변경 \(String(describing: report.changed)) · 실패 \(String(describing: report.failed)) · 미지원 \(String(describing: report.unsupported))")
    }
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
    /// Presentation only: serialized evidence and enum identifiers stay unchanged.
    static func label(_ value: String) -> String {
        let labels = ["Unknown": String(localized: "알 수 없음"), "unknown": String(localized: "알 수 없음"), "Walking": String(localized: "걷기"), "Cycling": String(localized: "자전거"), "Driving": String(localized: "차량"),
         "photoLocations": String(localized: "사진 촬영 위치와 직접 연결한 장소"), "photoGPS": String(localized: "사진 EXIF 촬영 위치"),
         "humanPhotoPlace": String(localized: "직접 연결한 사진 장소 · GPS 측정 아님"),
         "reviewedPhotoLocation": String(localized: "검토한 사진 위치 추정 · GPS 측정 아님"),
         "Synthetic fixture": String(localized: "합성 검증 자료"), "Other / user-provided": String(localized: "기타 · 직접 제공한 자료"),
         "Road vehicle": String(localized: "차량"), "Rail / transit": String(localized: "기차·지하철"), "Flight": String(localized: "비행기"), "Ferry": String(localized: "배"),
         "Unreviewed": String(localized: "검토 전"), "Accepted": String(localized: "채택"), "Dismissed": String(localized: "제외"),
         "Movement candidate": String(localized: "이동 구간"), "Unknown interval": String(localized: "기록 공백"),
         "Embedded GPS · observed metadata": String(localized: "사진에 기록된 GPS"),
         "Reviewed archive estimate · inferred location": String(localized: "앞뒤 위치로 추정한 위치"),
         "직접 연결한 장소 · 사용자 기록, GPS 측정 아님": String(localized: "직접 고른 위치"), "Location unknown": String(localized: "위치 정보 없음"),
         "Google Timeline provider interpretation · not raw GPS or confirmed presence": String(localized: "Google 타임라인의 추정 · 원시 GPS나 실제 방문 확인이 아닙니다"),
         "Capture time unknown": String(localized: "촬영 시각 미확인"), "Recorded time set aside": String(localized: "촬영 시각 미확인 · 저장할 때 붙은 시각"), "Timezone unknown": String(localized: "촬영 시간대 미확인"),
         "Embedded offset plus user correction": String(localized: "카메라 시계를 옮긴 시각"),
         "Embedded UTC offset": String(localized: "사진에 기록된 시간대"), "Embedded metadata · Image I/O": String(localized: "사진 원본 정보 · Image I/O"),
         "직접 그린 경로": String(localized: "직접 그린 경로"), "recorded": String(localized: "기록된 위치"), "interpolated": String(localized: "보간한 위치"), "observed": String(localized: "관측"), "inferred": String(localized: "추정"),
         // A rail access part's side, saved in Korean.
         "열차 출발 전": String(localized: "열차 출발 전"), "열차 도착 후": String(localized: "열차 도착 후")]
        return labels[value] ?? value
    }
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
    static func evidenceTitle(_ value: String) -> String {
        let prefix = "여행 사진의 EXIF 위치 · "
        guard value.hasPrefix(prefix), value.hasSuffix("장") else { return value }
        let count = value.dropFirst(prefix.count).dropLast()
        guard !count.isEmpty, count.allSatisfy({ $0.isASCII && $0.isNumber }) else { return value }
        return String(localized: "여행 사진의 EXIF 위치") + " · " + AppLanguage.photos(String(count))
    }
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
        if parameters?.isEstimate == true {
            return String(localized: "앱이 추정한 촬영 시각")
        }
        if parameters?.reportedCaptureTime != nil {
            return String(localized: "직접 입력한 시각")
        }
        if resolution.corrected != nil, let parameters, let zone = parameters.timeZoneID {
            return String(localized: "고른 시간대 · \(String(describing: PhotoInfoText.zoneName(zone, at: resolution.corrected ?? Date())))")
        }
        return label(resolution.timeBasis)
    }

}
