import Foundation

/// Conditions used for a position hypothesis, not evidence of the traveled path.
public struct GeotagInterpolationParameters: Codable, Equatable, Sendable {
    public let maximumGap: TimeInterval
    public let maximumSpeed: Double

    public init(maximumGap: TimeInterval, maximumSpeed: Double) throws {
        guard maximumGap.isFinite, maximumGap > 0, maximumSpeed.isFinite, maximumSpeed > 0 else {
            throw LibraryError.temporal(String(localized: "위치 제안의 최대 공백·속도는 유효한 양수여야 합니다."))
        }
        self.maximumGap = maximumGap; self.maximumSpeed = maximumSpeed
    }
    private enum CodingKeys: String, CodingKey { case maximumGap, maximumSpeed }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        try self.init(maximumGap:values.decode(TimeInterval.self,forKey:.maximumGap),maximumSpeed:values.decode(Double.self,forKey:.maximumSpeed))
    }
}
