import Foundation

/// User-visible assumptions over a network path, not observed speed or traffic data.
public struct PlannedRouteTimeAssumptions: Codable, Equatable, Sendable {
    public let version: String
    public let minimumMetersPerSecond: Double
    public let maximumMetersPerSecond: Double
    public let additionalSeconds: Double
    public init(minimumMetersPerSecond: Double, maximumMetersPerSecond: Double, additionalSeconds: Double) {
        version = "assumed-network-speed-edges-v1"
        self.minimumMetersPerSecond = minimumMetersPerSecond
        self.maximumMetersPerSecond = maximumMetersPerSecond
        self.additionalSeconds = additionalSeconds
    }
    public func validate(for mode: RoadMode) throws {
        let ceiling: Double = switch mode { case .walking: 3; case .cycling: 15; case .driving: 200 / 3.6 }
        guard version == "assumed-network-speed-edges-v1", minimumMetersPerSecond.isFinite, maximumMetersPerSecond.isFinite,
              minimumMetersPerSecond >= 0.1, minimumMetersPerSecond <= maximumMetersPerSecond,
              maximumMetersPerSecond <= ceiling, additionalSeconds.isFinite, (0...86400).contains(additionalSeconds) else {
            throw ItineraryError.invalid(String(localized: "가정한 속도 범위와 추가 시간을 확인하세요. 선택한 이동 방식의 경로 계산 범위 안이어야 합니다."))
        }
    }
    public func duration(for segments: [NetworkPathTimingSegment], mode: RoadMode) throws -> PlannedRouteDuration {
        try validate(for: mode)
        guard !segments.isEmpty, segments.count < 100_000,
              segments.allSatisfy({ $0.minimumSeconds.isFinite && $0.minimumSeconds >= 0 && $0.maximumSeconds.isFinite && $0.maximumSeconds >= $0.minimumSeconds }) else {
            throw ItineraryError.invalid(String(localized: "유효한 도로망 구간에서만 이동시간을 가정할 수 있습니다."))
        }
        let minimum = segments.reduce(0) { $0 + $1.minimumSeconds } + additionalSeconds
        let maximum = segments.reduce(0) { $0 + $1.maximumSeconds } + additionalSeconds
        guard minimum.isFinite, maximum.isFinite else { throw ItineraryError.invalid(String(localized: "계산할 수 있는 이동시간 범위를 벗어났습니다.")) }
        return PlannedRouteDuration(minimumSeconds: minimum, maximumSeconds: maximum)
    }
}

public struct PlannedRouteDuration: Codable, Equatable, Sendable {
    public let minimumSeconds: Double
    public let maximumSeconds: Double
}
