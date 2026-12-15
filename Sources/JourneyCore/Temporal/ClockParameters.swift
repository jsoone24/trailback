import Foundation

public struct ClockParameters: Codable, Equatable, Sendable {
    public enum RepeatedTime: String, Codable, CaseIterable, Sendable { case earlier, later }
    public let timeZoneID: String?
    public let repeatedTime: RepeatedTime
    public let offsetSeconds: Double
    public let driftPPM: Double
    public let anchor: Date?
    /// A capture time the owner typed in: their own statement, not EXIF.
    public let reportedCaptureTime: Date?
    /// A capture time the app inferred (for a received photo, from the traveller's own photos of the
    /// same scene). Used for ordering like any corrected time, but never shown or exported as the
    /// owner's own time or as a recorded one.
    public let estimatedCaptureTime: Date?
    /// The recorded time is a placeholder a tool stamped when the photo was saved, not a capture time
    /// (`PlaceholderTimeDetector`): the photo has no time until one is estimated or the owner gives one.
    /// The original and its recorded metadata are untouched. Absent in older archives.
    public let recordedTimeSetAside: Bool?

    public init(timeZoneID: String? = nil, repeatedTime: RepeatedTime = .earlier, offsetSeconds: Double = 0, driftPPM: Double = 0, anchor: Date? = nil, reportedCaptureTime:Date? = nil,
        estimatedCaptureTime: Date? = nil, recordedTimeSetAside: Bool = false) {
        self.timeZoneID = timeZoneID?.isEmpty == false ? timeZoneID : nil
        self.repeatedTime = repeatedTime
        self.offsetSeconds = offsetSeconds
        self.driftPPM = driftPPM
        self.anchor = anchor
        self.reportedCaptureTime = reportedCaptureTime
        self.estimatedCaptureTime = estimatedCaptureTime
        self.recordedTimeSetAside = recordedTimeSetAside ? true : nil
    }
    /// Whether this only sets the recorded time aside, leaving the photo without a time.
    public var setsRecordedTimeAside: Bool { recordedTimeSetAside == true && reportedCaptureTime == nil && estimatedCaptureTime == nil }
    /// Whether this sets an inferred time rather than the photo's own or the owner's.
    public var isEstimate: Bool { estimatedCaptureTime != nil }
    public static func align(camera: Date, reference: Date) -> Self {
        Self(offsetSeconds: reference.timeIntervalSince(camera), anchor: camera)
    }
    public static func align(cameraStart: Date, referenceStart: Date, cameraEnd: Date, referenceEnd: Date) throws -> Self {
        let elapsed = cameraEnd.timeIntervalSince(cameraStart)
        guard elapsed > 0 else { throw LibraryError.temporal(String(localized: "두 번째 기준 사진은 첫 번째 사진보다 나중에 촬영한 사진을 선택하세요.")) }
        let initial = referenceStart.timeIntervalSince(cameraStart)
        let drift = (referenceEnd.timeIntervalSince(cameraEnd) - initial) / elapsed * 1_000_000
        guard drift.isFinite, abs(drift) <= 10_000 else { throw LibraryError.temporal(String(localized: "두 기준 시각으로 계산한 오차율이 1%를 넘습니다. 기준 사진을 다시 고르거나 시차만 보정하세요.")) }
        return Self(offsetSeconds: initial, driftPPM: drift, anchor: cameraStart)
    }
}
