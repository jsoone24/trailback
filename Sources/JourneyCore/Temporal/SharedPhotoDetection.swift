import Foundation

/// Why a photo looks like one someone else sent after the trip, and what it still says about when it
/// was taken. Messengers and shared albums re-encode a photo and drop its capture time, camera and
/// position; what is left is the moment it was sent or saved, in the file name or the file date.
/// That moment is an upper bound: the photo was taken then or earlier, never later.
public struct SharedPhotoDetection: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// The file name is one a messenger gives a received photo (KakaoTalk_…, IMG-…-WA…, …).
        case messengerFilename
        /// No capture time in the file.
        case noCaptureTime
        /// The recorded time is the moment the file was sent or saved, not when it was taken.
        case captureTimeIsTransferTime
        /// No camera make or model: a re-encoded copy, not a camera original.
        case noCamera
        /// Pixel size of a messenger or shared-album downscale (long edge 1280, 1600, 2048…).
        case messengerSize
        /// No recorded position.
        case noGPS
        /// A screenshot: what it shows, not where it was taken.
        case screenshot
        /// The recorded time is one of a run a tool stamped one second apart (`PlaceholderTimeDetector`).
        case placeholderTime
    }
    public enum Channel: String, Codable, Sendable { case kakaoTalk, whatsApp, telegram, line, facebook, screenshot }
    public enum BoundBasis: String, Codable, Sendable { case filename, fileDate, recordedTime }

    public let reasons: [Reason]
    public let channel: Channel?
    /// When the photo was sent or saved: it was taken at this moment or before.
    public let latestCapture: Date?
    public let boundBasis: BoundBasis?
    /// Order among photos received together: a messenger keeps the sender's order, which is the order they were taken.
    public let sequence: Double?
    /// Whether the photo's own time cannot be used: it has none, or it is the transfer time.
    public let needsTime: Bool
    /// Whether the photo has no position of its own.
    public let needsPlace: Bool

    public init(reasons: [Reason], channel: Channel?, latestCapture: Date?, boundBasis: BoundBasis?, sequence: Double?, needsTime: Bool, needsPlace: Bool) {
        self.reasons = reasons; self.channel = channel; self.latestCapture = latestCapture; self.boundBasis = boundBasis
        self.sequence = sequence; self.needsTime = needsTime; self.needsPlace = needsPlace
    }

    /// The reasons as the owner reads them, most telling first.
    public var summary: String {
        var parts: [String] = []
        if let channel { parts.append(Self.channelName(channel)) }
        for reason in reasons {
            switch reason {
            case .messengerFilename, .screenshot: continue
            case .noCaptureTime: parts.append(String(localized: "촬영 시각 기록 없음"))
            case .captureTimeIsTransferTime: parts.append(String(localized: "기록된 시각이 받은 시각"))
            case .placeholderTime: parts.append(String(localized: "저장할 때 붙은 시각"))
            case .noCamera: parts.append(String(localized: "카메라 정보 없음"))
            case .messengerSize: parts.append(String(localized: "메신저 크기로 줄어든 사진"))
            case .noGPS: parts.append(String(localized: "위치 기록 없음"))
            }
        }
        return parts.joined(separator: " · ")
    }

    static func channelName(_ channel: Channel) -> String {
        switch channel {
        case .kakaoTalk: String(localized: "카카오톡으로 받은 사진")
        case .whatsApp: String(localized: "WhatsApp으로 받은 사진")
        case .telegram: String(localized: "텔레그램으로 받은 사진")
        case .line: String(localized: "LINE으로 받은 사진")
        case .facebook: String(localized: "페이스북·메신저에서 받은 사진")
        case .screenshot: String(localized: "화면 캡처")
        }
    }
}

public enum SharedPhotoDetector {
    /// Long edges messengers and shared albums resize to. Only a hint: a camera can produce them too.
    public static let messengerLongEdges: Set<Int> = [800, 960, 1024, 1080, 1280, 1440, 1600, 2048, 2560]
    /// How close a recorded time must be to the transfer time to be that time.
    static let sameMomentSeconds: TimeInterval = 120

    /// What a file name says: the messenger, the moment it was saved (taken at or before it), and
    /// the order inside a batch. A local time is read in each of `zones` and the latest reading is
    /// kept, so the bound holds whichever zone the receiving phone was set to.
    public struct NameReading: Equatable, Sendable {
        public let channel: SharedPhotoDetection.Channel
        public let latest: Date?
        public let sequence: Double?
        /// Whether the name gives a time of day (not a date only), so a recorded time can be compared with it.
        public var exact: Bool = true
    }

    /// Every name `readName` recognises starts with one of these (lowercased).
    static let namePrefixes = ["kakaotalk", "img-", "whatsapp image", "photo_", "line_", "fb_img_", "received_", "screenshot", "screen shot", "스크린샷"]
    private static let compiled: [String: NSRegularExpression] = {
        let patterns = [kakaoPattern, kakaoPhotoPattern, whatsAppPattern, whatsAppImagePattern, telegramPattern, facebookPattern,
            receivedPattern, androidScreenshotPattern, screenshotPattern]
        var result: [String: NSRegularExpression] = [:]
        for pattern in patterns { result[pattern] = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }
        return result
    }()
    static func regex(_ pattern: String) -> NSRegularExpression? { compiled[pattern] }
    static let kakaoPattern = #"^KakaoTalk_(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})(\d{3})?"#
    static let kakaoPhotoPattern = #"^KakaoTalk_Photo_(\d{4})-(\d{2})-(\d{2})-(\d{2})-(\d{2})-(\d{2})(?:[-_](\d+))?"#
    static let whatsAppPattern = #"^IMG-(\d{4})(\d{2})(\d{2})-WA(\d{4,})"#
    static let whatsAppImagePattern = #"^WhatsApp Image (\d{4})-(\d{2})-(\d{2}) at (\d{1,2})\.(\d{2})\.(\d{2})(?:\s?([AaPp][Mm]))?(?:\s?\((\d+)\))?"#
    static let telegramPattern = #"^photo_(\d{4})-(\d{2})-(\d{2})_(\d{2})-(\d{2})-(\d{2})(?:\s?\((\d+)\))?"#
    static let facebookPattern = #"^FB_IMG_(\d{13})"#
    static let receivedPattern = #"^received_\d{6,}"#
    static let androidScreenshotPattern = #"^Screenshot_(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})"#
    static let screenshotPattern = #"^(?:Screenshot|Screen Shot|스크린샷) (\d{4})-(\d{2})-(\d{2})"#

    /// A cheap first look: whether the name could be one a messenger gives (no pattern is read).
    public static func mayBeMessengerName(_ filename: String) -> Bool {
        let lowered = filename.lowercased()
        return namePrefixes.contains { $0 != "screenshot" && $0 != "screen shot" && $0 != "스크린샷" && lowered.hasPrefix($0) }
    }

    public static func readName(_ filename: String, zones: [TimeZone]) -> NameReading? {
        let name = (filename as NSString).deletingPathExtension
        // Most library photos are camera originals: one cheap look at the start of the name first.
        let lowered = name.lowercased()
        guard namePrefixes.contains(where: lowered.hasPrefix) else { return nil }
        func groups(_ pattern: String) -> [String?]? {
            guard let regex = Self.regex(pattern),
                  let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { return nil }
            return (0..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: name).map { String(name[$0]) }
            }
        }
        func int(_ value: String?) -> Int? { value.flatMap { Int($0) } }
        func wall(_ g: [String?], _ y: Int, _ hour: Int?, ampm: String? = nil) -> (Date, Double)? {
            guard let year = int(g[y]), let month = int(g[y + 1]), let day = int(g[y + 2]) else { return nil }
            var h = hour.flatMap { int(g[$0]) } ?? 23, m = hour.flatMap { int(g[$0 + 1]) } ?? 59, s = hour.flatMap { int(g[$0 + 2]) } ?? 59
            if let ampm = ampm?.lowercased() { if ampm == "pm", h < 12 { h += 12 } else if ampm == "am", h == 12 { h = 0 } }
            guard (1...12).contains(month), (1...31).contains(day), (0...23).contains(h), (0...59).contains(m), (0...59).contains(s) else { return nil }
            guard let latest = latestInstant(year: year, month: month, day: day, hour: h, minute: m, second: s, zones: zones) else { return nil }
            return (latest, Double(((year * 100 + month) * 100 + day) * 86_400 + h * 3600 + m * 60 + s))
        }
        if let g = groups(kakaoPattern), let (latest, order) = wall(g, 1, 4) {
            return .init(channel: .kakaoTalk, latest: latest, sequence: order + Double(int(g[7]) ?? 0) / 1000)
        }
        if let g = groups(kakaoPhotoPattern), let (latest, order) = wall(g, 1, 4) {
            return .init(channel: .kakaoTalk, latest: latest, sequence: order + Double(int(g[7]) ?? 0) / 1000)
        }
        if name.lowercased().hasPrefix("kakaotalk") { return .init(channel: .kakaoTalk, latest: nil, sequence: nil) }
        if let g = groups(whatsAppPattern), let (latest, order) = wall(g, 1, nil) {
            // The date the file was received, without a time of day; the counter keeps the receive order.
            return .init(channel: .whatsApp, latest: latest, sequence: order + Double(int(g[4]) ?? 0) / 100_000, exact: false)
        }
        if let g = groups(whatsAppImagePattern),
           let (latest, order) = wall(g, 1, 4, ampm: g[7]) {
            return .init(channel: .whatsApp, latest: latest, sequence: order + Double(int(g[8]) ?? 0) / 1000)
        }
        if let g = groups(telegramPattern), let (latest, order) = wall(g, 1, 4) {
            return .init(channel: .telegram, latest: latest, sequence: order + Double(int(g[7]) ?? 0) / 1000)
        }
        if name.uppercased().hasPrefix("LINE_") { return .init(channel: .line, latest: nil, sequence: nil) }
        if let g = groups(facebookPattern), let millis = int(g[1]) {
            let date = Date(timeIntervalSince1970: Double(millis) / 1000)
            return .init(channel: .facebook, latest: date, sequence: date.timeIntervalSince1970)
        }
        if groups(receivedPattern) != nil { return .init(channel: .facebook, latest: nil, sequence: nil) }
        if let g = groups(androidScreenshotPattern), let (latest, order) = wall(g, 1, 4) {
            return .init(channel: .screenshot, latest: latest, sequence: order)
        }
        if let g = groups(screenshotPattern), let (latest, order) = wall(g, 1, nil) {
            return .init(channel: .screenshot, latest: latest, sequence: order, exact: false)
        }
        return nil
    }

    /// Whether a photo looks received from someone else, and what its name and file still bound.
    /// Nil for the traveller's own photos, including those without camera information (in-app
    /// cameras, panoramas, exports, scans, screenshots): without a messenger's name a photo's own
    /// capture time is never set aside. `fileModified` is the file's modification date on this Mac;
    /// it bounds the capture time from above but is never evidence that the photo was received,
    /// since an untouched original keeps a modification date equal to its capture time.
    ///
    /// - A messenger name (KakaoTalk_…, IMG-…-WA…, …): received. Its time needs estimating when the file
    ///   has none, or when the recorded time is the moment in the name (the messenger stamped it).
    /// - No messenger name, no camera, a messenger or shared-album downscale size, and no position:
    ///   received from a shared album; only a missing time may be estimated, an existing one is kept.
    public static func detect(filename: String, metadata: PhotoMetadata, fileModified: Date?, zones: [TimeZone]) -> SharedPhotoDetection? {
        let name = readName(filename, zones: zones)
        let hasCamera = !(metadata.camera ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        let hasGPS = metadata.latitude != nil && metadata.longitude != nil
        let wall = metadata.capturedAt.flatMap(wallComponents)
        let messenger = name.map { $0.channel != .screenshot } ?? false
        // A screenshot shows something, it was not taken anywhere: never a received photo to place.
        let screenshot = name?.channel == .screenshot || (!hasCamera && (filename as NSString).pathExtension.lowercased() == "png")
        let downscaled = messengerLongEdges.contains(max(metadata.width, metadata.height))
        var reasons: [SharedPhotoDetection.Reason] = []
        if let name { reasons.append(name.channel == .screenshot ? .screenshot : .messengerFilename) }
        else if screenshot { reasons.append(.screenshot) }
        if wall == nil { reasons.append(.noCaptureTime) }
        // A recorded time equal to the moment in a messenger's name is that moment, not the capture.
        var transfer = false
        if messenger, let wall, let name, name.exact, let moment = name.latest {
            let recorded = instants(wall, zones: zones + [CameraClock.offsetZone(metadata.timezoneOffset)].compactMap { $0 })
            transfer = recorded.contains { abs($0.timeIntervalSince(moment)) <= sameMomentSeconds }
            if transfer { reasons.append(.captureTimeIsTransferTime) }
        }
        if !hasCamera { reasons.append(.noCamera) }
        if downscaled { reasons.append(.messengerSize) }
        if !hasGPS { reasons.append(.noGPS) }
        let fromAlbum = !messenger && !screenshot && !hasCamera && downscaled && !hasGPS
        guard messenger || fromAlbum else { return nil }
        // Every moment the photo was already sent or saved by; the earliest is the tightest bound.
        var bounds: [(Date, SharedPhotoDetection.BoundBasis)] = []
        if let latest = name?.latest { bounds.append((latest, .filename)) }
        if let fileModified { bounds.append((fileModified, .fileDate)) }
        if transfer, let wall, let latest = instants(wall, zones: zones).max() { bounds.append((latest, .recordedTime)) }
        let bound = bounds.min { $0.0 < $1.0 }
        return .init(reasons: reasons, channel: name?.channel, latestCapture: bound?.0, boundBasis: bound?.1,
            // Only a messenger's name keeps the order photos were sent in; a file date is the order they were copied.
            sequence: messenger ? name?.sequence : nil,
            // A messenger file that kept a capture time other than the transfer time was sent as an original.
            needsTime: wall == nil || transfer, needsPlace: !hasGPS)
    }

    static func wallComponents(_ text: String) -> DateComponents? {
        guard PhotoMetadata.captureDay(text) != nil else { return nil }
        let numbers = text.prefix(19).split(whereSeparator: { $0 == ":" || $0 == " " }).compactMap { Int($0) }
        guard numbers.count == 6 else { return nil }
        return DateComponents(year: numbers[0], month: numbers[1], day: numbers[2], hour: numbers[3], minute: numbers[4], second: numbers[5])
    }

    static func instants(_ wall: DateComponents, zones: [TimeZone]) -> [Date] {
        zones.compactMap { zone in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return calendar.date(from: wall)
        }
    }

    static func latestInstant(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int, zones: [TimeZone]) -> Date? {
        instants(DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second),
            zones: zones.isEmpty ? [.gmt] : zones).max()
    }
}
