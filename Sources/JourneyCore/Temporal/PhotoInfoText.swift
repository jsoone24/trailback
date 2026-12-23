import Foundation

/// The owner's words for one photo's time and place, in 사진 정보 and 시간 고치기: local times, the
/// trip day and plain names, never UTC strings, raw identifiers or enum values.
public enum PhotoInfoText {
    /// "6월 14일 10:00" from the wall-clock reading the library keeps ("2026:06:14 10:00:00"); nil when unreadable.
    public static func wallTime(_ stamp: String?) -> String? {
        guard let stamp else { return nil }
        let numbers = stamp.prefix(19).split(whereSeparator: { ":- T".contains($0) }).compactMap { Int($0) }
        guard numbers.count >= 5, (1...12).contains(numbers[1]), (1...31).contains(numbers[2]),
              (0...23).contains(numbers[3]), (0...59).contains(numbers[4]) else { return nil }
        if AppLanguage.isEnglish {
            let months = ZoneFormatter(); months.locale = AppLanguage.locale
            return months.shortMonthSymbols[numbers[1] - 1] + String(format: " %d %02d:%02d", numbers[2], numbers[3], numbers[4])
        }
        return String(format: "%d월 %d일 %02d:%02d", numbers[1], numbers[2], numbers[3], numbers[4])
    }

    /// "6월 14일 10:00 (현지) · 2일차": `(현지)` only when the time was read in the zone of the place,
    /// "추정" when the app estimated it.
    public static func captureLine(_ time: String, isLocal: Bool, dayNumber: Int?, estimated: Bool) -> String {
        [isLocal ? String(localized: "\(String(describing: time)) (현지)") : time, dayNumber.map { String(localized: "\(String(describing: $0))일차") }, estimated ? String(localized: "추정 시각") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// "카메라 시간대 +09:00", from the offset the photo recorded ("+09:00").
    public static func cameraZone(_ recordedOffset: String?) -> String {
        guard let recordedOffset, offsetSeconds(recordedOffset) != nil else { return String(localized: "카메라 시간대 미확인") }
        return String(localized: "카메라 시간대 \(String(describing: recordedOffset))")
    }

    /// Seconds east of Greenwich for a recorded offset ("+09:00", "-05:30"); nil when it is not one.
    public static func offsetSeconds(_ offset: String) -> Int? {
        guard let match = offset.wholeMatch(of: /([+-])([0-9]{2}):([0-5][0-9])/),
              let hours = Int(match.2), let minutes = Int(match.3), hours <= 14 else { return nil }
        return (hours * 3600 + minutes * 60) * (match.1 == "-" ? -1 : 1)
    }

    /// How a reviewed location estimate was made, for 자세한 정보.
    public static func estimateKind(_ kind: LocationEstimate.Kind) -> String {
        switch kind {
        case .recorded: String(localized: "같은 시각에 기록된 위치")
        case .interpolated: String(localized: "앞뒤 위치로 추정한 위치")
        }
    }

    /// "+09:00" for `seconds` east of Greenwich.
    public static func offset(_ seconds: Int) -> String {
        let total = abs(seconds)
        return String(format: "%@%02d:%02d", seconds < 0 ? "-" : "+", total / 3600, total % 3600 / 60)
    }

    /// "대한민국 시간 · Seoul (+09:00)": the zone's name, its city and its offset at `date`.
    public static func zoneName(_ identifier: String, at date: Date) -> String {
        guard let zone = TimeZone(identifier: identifier) else { return identifier }
        let offset = offset(zone.secondsFromGMT(for: date))
        if ["UTC", "GMT", "Etc/UTC", "Etc/GMT"].contains(identifier) || identifier.hasPrefix("Etc/") || identifier.hasPrefix("GMT") {
            return String(localized: "표준시 \(String(describing: offset))")
        }
        let city = identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? identifier
        guard let name = zone.localizedName(for: .generic, locale: AppLanguage.locale) else { return "\(city) (\(offset))" }
        return "\(name) · \(city) (\(offset))"
    }

    /// The zones to offer for a photo: the likely ones first, as given and without repeats, then every
    /// other zone the Mac knows, by offset at `date` and then by name.
    public static func zoneChoices(likely: [String], at date: Date) -> (likely: [String], others: [String]) {
        var seen = Set<String>()
        let first = likely.filter { TimeZone(identifier: $0) != nil && seen.insert($0).inserted }
        let others = TimeZone.knownTimeZoneIdentifiers.filter { !seen.contains($0) }
            .map { ($0, TimeZone(identifier: $0)?.secondsFromGMT(for: date) ?? 0) }
            .sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.0)
        return (first, others)
    }
}

/// A clock shift, edited as days, hours and minutes; seconds a stored shift carries beyond whole minutes stay.
public struct ClockShift: Equatable {
    public var days: Int
    public var hours: Int
    public var minutes: Int
    public var seconds: Double
    public init(days: Int = 0, hours: Int = 0, minutes: Int = 0, seconds: Double = 0) {
        self.days = days; self.hours = hours; self.minutes = minutes; self.seconds = seconds
    }
    public init(_ total: Double) {
        let whole = Int(total.rounded(.towardZero))
        self.init(days: whole / 86_400, hours: whole % 86_400 / 3600, minutes: whole % 3600 / 60, seconds: total - Double(whole / 60 * 60))
    }
    public var total: Double { Double(days * 86_400 + hours * 3600 + minutes * 60) + seconds }
}

extension PhotoInfoText {
    /// Presentation only: serialized evidence and enum identifiers stay unchanged.
    public static func label(_ value: String) -> String {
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
         "Embedded UTC offset": String(localized: "사진에 기록된 시간대"), "Embedded metadata · Image I/O": String(localized: "사진 원본 정보 · Image I/O"), "Embedded metadata": String(localized: "사진 원본 정보"),
         "직접 그린 경로": String(localized: "직접 그린 경로"), "recorded": String(localized: "기록된 위치"), "interpolated": String(localized: "보간한 위치"), "observed": String(localized: "관측"), "inferred": String(localized: "추정"),
         // A rail access part's side, saved in Korean.
         "열차 출발 전": String(localized: "열차 출발 전"), "열차 도착 후": String(localized: "열차 도착 후")]
        return labels[value] ?? value
    }
    public static func timeBasis(_ resolution: CameraClock.Resolution, parameters: ClockParameters?) -> String {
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

extension PhotoInfoText {
    /// The first line of a time fix's stored reason; a restore reads "이전 시간으로 되돌림". The rest
    /// (record ids, the suggestion's details) stays in the stored record.
    public static func clockReason(_ reason: String) -> String {
        let first = reason.split(separator: "\n").first.map(String.init) ?? ""
        if first.hasPrefix("시간 보정 기록 복원") || first == "이전 시간으로 되돌림" { return String(localized: "이전 시간으로 되돌림") }
        // Reasons the app saves word for word, shown in the reader's language; kept in Korean when saved.
        let saved = [LibrarySession.placeholderTimeReason + " 1초 간격으로 이어진 사진 묶음입니다.",
                     LibrarySession.placeholderTimeReason + " 다시 확인해 기록된 시각으로 되돌렸습니다."]
        if saved.contains(first) { return String(localized: String.LocalizationValue(first)) }
        if let shown = savedSentences(first) { return shown }
        return AppLanguage.isEnglish ? zoneReading(first) ?? first : first
    }
    /// A place fix's reason the app wrote itself, in the reader's language; saved as written.
    public static func placeReason(_ reason: String) -> String {
        reason == "지도에서 옮긴 위치" ? String(localized: "지도에서 옮긴 위치") : savedSentences(reason) ?? reason
    }
    /// A reason made only of sentences the app saves word for word in Korean (the received-photo
    /// estimates of `LibrarySession+SharedPhotoRecovery`, `BlockPlacement.reason`), each shown in the
    /// reader's language; nil for any other text. The saved reason is not changed.
    static func savedSentences(_ reason: String) -> String? {
        let known: Set<String> = [
            "받은 사진의 촬영 시각을 추정했습니다.", "추정을 거두어 사진 자체의 시각으로 되돌렸습니다.", "결정을 되돌렸습니다.",
            "받은 사진의 추정 시각을 직접 확인했습니다.", "받은 사진의 추정 시각을 거두었습니다.",
            "받은 사진의 추정 위치를 직접 확인했습니다.", "받은 사진의 추정 위치 확인을 되돌렸습니다.", "GPS 측정이 아닙니다.",
            "내 사진과 같은 사진의 촬영 시각입니다.", "같은 장면을 찍은 내 사진들의 시각입니다.", "함께 받은 사진들 사이의 시각입니다.",
            "이 Mac의 사진 모델이 고른 장소의 시각입니다.", "사진에 남은 GPS 시각입니다.",
            "사진에 남은 위치에서 찍은 내 사진들의 시각입니다.", "비슷한 내 사진들이 찍힌 머문 동안의 시각입니다.",
            "묶음에 넣은 사진 · 묶음 위치로 맞춤 · 원본 GPS는 그대로"]
        let parts = reason.components(separatedBy: ". ")
        let sentences = parts.indices.map { parts[$0] + ($0 < parts.count - 1 ? "." : "") }
        guard sentences.allSatisfy(known.contains) else { return nil }
        return sentences.map(AppLanguage.shown).joined(separator: " ")
    }
    /// The reason the app wrote when it read a photo's clock in a zone (`LibrarySession.assumedZoneReason`),
    /// for an English reader: it is saved and compared in Korean, with the zone's name in the middle.
    static func zoneReading(_ reason: String) -> String? {
        let lead = "사진에 시간대 기록이 없어 "
        guard reason.hasPrefix(lead) else { return nil }
        let body = reason.dropFirst(lead.count)
        let readings: [(String, String, (String) -> String)] = [
            ("GPS 시각(UTC)에 맞춰 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 GPS 시각(UTC)에 맞춰 \(String(describing: $0))의 시각으로 읽었습니다.") }),
            ("촬영 위치의 시간대 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 촬영 위치의 시간대 \(String(describing: $0))의 시각으로 읽었습니다.") }),
            ("앞뒤 경로가 이어지는 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 앞뒤 경로가 이어지는 \(String(describing: $0))의 시각으로 읽었습니다.") }),
            ("같은 카메라의 앞뒤 사진과 같은 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 같은 카메라의 앞뒤 사진과 같은 \(String(describing: $0))의 시각으로 읽었습니다.") }),
            ("다른 근거를 찾지 못해 여행 시간대 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 다른 근거를 찾지 못해 여행 시간대 \(String(describing: $0))의 시각으로 읽었습니다.") }),
            ("다른 근거를 찾지 못해 앞서 읽은 ", "의 시각을 그대로 둡니다.", { String(localized: "사진에 시간대 기록이 없어 다른 근거를 찾지 못해 앞서 읽은 \(String(describing: $0))의 시각을 그대로 둡니다.") }),
            ("비행 중에 찍혀 이륙 전 같은 기기의 ", " 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 비행 중에 찍혀 이륙 전 같은 기기의 \(String(describing: $0)) 시각으로 읽었습니다.") }),
            ("기내 화면의 도착지 현지 시각에 맞춰 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 기내 화면의 도착지 현지 시각에 맞춰 \(String(describing: $0))의 시각으로 읽었습니다.") }),
            ("비행기가 내린 뒤 도착지 ", "의 시각으로 읽었습니다.", { String(localized: "사진에 시간대 기록이 없어 비행기가 내린 뒤 도착지 \(String(describing: $0))의 시각으로 읽었습니다.") }),
        ]
        for (start, end, english) in readings where body.hasPrefix(start) && body.hasSuffix(end) && body.count >= start.count + end.count {
            return english(String(body.dropFirst(start.count).dropLast(end.count)))
        }
        return nil
    }
}

extension PhotoInfoText {
    /// How the place a photo stands at was found, under its place name.
    public static func positionBasis(_ basis: PhotoMapPosition.Basis?, anchorIsEstimate: Bool) -> String {
        switch basis {
        case .proposal: String(localized: "앱이 추정한 위치")
        case .humanAnchor: String(localized: "직접 고른 위치")
        case .reviewedEstimate: anchorIsEstimate ? String(localized: "바뀐 시간에 맞춰 짐작한 위치") : String(localized: "앞뒤 위치로 추정한 위치")
        case .embedded: String(localized: "사진에 기록된 GPS")
        case .unknown, nil: String(localized: "위치 정보 없음")
        }
    }
}
