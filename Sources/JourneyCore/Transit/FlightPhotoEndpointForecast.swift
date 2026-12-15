import Foundation

/// Display-only uniform-time endpoint model, never measured GPS, a geotag proof,
/// or evidence of the path actually flown. Kept separate from LocationEstimate.
public struct FlightPhotoEndpointForecast: Codable, Equatable, Sendable {
    public static let methodVersion = "declared-flight-endpoint-time-forecast-v1"
    public let coordinate: GeoCoordinate
    public let progressFraction: Double
    public let elapsedSeconds: Double
    public let durationSeconds: Double
    public let conditionalRadiusMeters: Double
    public let maximumSpeedMetersPerSecond: Double
    public let endpointRadiusMeters: Double
    public let timeToleranceSeconds: Double
    public let method: String
    public let assumptions: [String]

    public static func make(at time: Date, annotation: FlightEvidenceAnnotation, maximumSpeed: Double,
        endpointRadius: Double, timeTolerance: Double) throws -> Self? {
        try Task.checkCancellation()
        let duration = annotation.arrival.timeIntervalSince(annotation.departure)
        guard time.timeIntervalSince1970.isFinite, annotation.departure.timeIntervalSince1970.isFinite,
              annotation.arrival.timeIntervalSince1970.isFinite, duration > 0, duration <= 7*86400,
              maximumSpeed.isFinite, maximumSpeed > 0, maximumSpeed <= 1000,
              endpointRadius.isFinite, (0...100000).contains(endpointRadius),
              timeTolerance.isFinite, (0...3600).contains(timeTolerance) else {
            throw LibraryError.temporal(String(localized: "비행 사진 예상에는 유효한 출발·도착 시각과 속도·위치·시각 범위가 필요합니다."))
        }
        _ = try GeoCoordinate(latitude: annotation.from.latitude, longitude: annotation.from.longitude)
        _ = try GeoCoordinate(latitude: annotation.to.latitude, longitude: annotation.to.longitude)
        let elapsed = time.timeIntervalSince(annotation.departure)
        guard elapsed >= 0, elapsed <= duration else { return nil }
        let distance = GeoMath.distance(annotation.from, annotation.to)
        guard distance > 1, distance / maximumSpeed <= duration,
              let coordinate = GeoMath.interpolate(annotation.from, annotation.to, fraction: elapsed / duration) else { return nil }
        // Under the declared endpoint/time/speed assumptions, any possible position
        // is within these triangle-inequality envelopes around the model center.
        // This is not a probability, camera-clock error bound or actual-route corridor.
        let fromEnvelope = endpointRadius + maximumSpeed*(elapsed + timeTolerance) + GeoMath.distance(annotation.from, coordinate)
        let toEnvelope = endpointRadius + maximumSpeed*(duration - elapsed + timeTolerance) + GeoMath.distance(annotation.to, coordinate)
        let radius = min(Double.pi*6_371_008.8, min(fromEnvelope, toEnvelope))
        guard radius.isFinite else { return nil }
        return .init(coordinate: coordinate, progressFraction: elapsed / duration, elapsedSeconds: elapsed, durationSeconds: duration,
            conditionalRadiusMeters: radius, maximumSpeedMetersPerSecond: maximumSpeed, endpointRadiusMeters: endpointRadius,
            timeToleranceSeconds: timeTolerance, method: Self.methodVersion,
            assumptions: [
                "입력한 공항과 출발·도착 시각 사이를 같은 비율로 진행한다고 가정한 표시용 예상입니다. 실제 비행 궤적·촬영 GPS가 아닙니다.",
                "가능 범위는 입력한 시각·공항 범위와 최대 속도 조건이 참일 때만 성립하는 기하학적 범위이며 정확도·확률 점수가 아닙니다.",
                "카메라 시계의 추가 오차, 실제 지연·대기·우회·바람과 항공편 운항·탑승 여부를 확인하지 않았습니다.",
                "GPS 보정·관측 위치·실제 이동 경로의 근거로 사용하지 않습니다."])
    }
}

extension FlightPhotoEndpointForecast {
    private enum CodingKeys: String, CodingKey {
        case coordinate, progressFraction, elapsedSeconds, durationSeconds, conditionalRadiusMeters,
            maximumSpeedMetersPerSecond, endpointRadiusMeters, timeToleranceSeconds, method, assumptions
    }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        coordinate = try values.decode(GeoCoordinate.self, forKey: .coordinate)
        progressFraction = try values.decode(Double.self, forKey: .progressFraction)
        elapsedSeconds = try values.decode(Double.self, forKey: .elapsedSeconds)
        durationSeconds = try values.decode(Double.self, forKey: .durationSeconds)
        conditionalRadiusMeters = try values.decode(Double.self, forKey: .conditionalRadiusMeters)
        maximumSpeedMetersPerSecond = try values.decode(Double.self, forKey: .maximumSpeedMetersPerSecond)
        endpointRadiusMeters = try values.decode(Double.self, forKey: .endpointRadiusMeters)
        timeToleranceSeconds = try values.decode(Double.self, forKey: .timeToleranceSeconds)
        method = try values.decode(String.self, forKey: .method)
        assumptions = try values.decode([String].self, forKey: .assumptions)
        guard durationSeconds.isFinite, durationSeconds > 0, durationSeconds <= 7*86400,
              elapsedSeconds.isFinite, (0...durationSeconds).contains(elapsedSeconds),
              progressFraction.isFinite, (0...1).contains(progressFraction), abs(progressFraction - elapsedSeconds/durationSeconds) <= 1e-12,
              conditionalRadiusMeters.isFinite, (0...Double.pi*6_371_008.8).contains(conditionalRadiusMeters),
              maximumSpeedMetersPerSecond.isFinite, maximumSpeedMetersPerSecond > 0, maximumSpeedMetersPerSecond <= 1000,
              endpointRadiusMeters.isFinite, (0...100000).contains(endpointRadiusMeters),
              timeToleranceSeconds.isFinite, (0...3600).contains(timeToleranceSeconds), method == Self.methodVersion,
              (1...8).contains(assumptions.count), assumptions.reduce(0, { $0 + $1.utf8.count }) <= 8192,
              assumptions.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw LibraryError.temporal(String(localized: "보관한 비행 사진 예상의 계산 조건·범위를 확인할 수 없습니다."))
        }
        _ = try GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}
