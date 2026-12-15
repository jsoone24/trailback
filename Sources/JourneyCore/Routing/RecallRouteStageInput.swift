import Foundation

/// Frozen, bounded source order for stage editing. Source/raw-byte verification belongs
/// to LibrarySession; this value preserves uncertainty and never creates new GPS points.
public struct RecallRouteStageInput: Sendable {
    public let points: [TrackObservation]

    public init(points: [TrackObservation]) throws {
        try Task.checkCancellation()
        guard (2...2000).contains(points.count), Set(points.map(\.id)).count == points.count,
              zip(points, points.dropFirst()).allSatisfy({ $0.timestamp < $1.timestamp }) else {
            throw Self.invalid(String(localized: "시각이 서로 다른 위치 기록을 순서대로 확인하세요. 중복·역전 기록을 먼저 보정해야 합니다."))
        }
        for point in points {
            guard point.timestamp.timeIntervalSince1970.isFinite, point.origin != .timelineDerived,
                  point.accuracyMeters.map({ $0.isFinite && (0...200).contains($0) }) ?? true else {
                throw Self.invalid(String(localized: "서비스의 장소 해석이나 넓은 위치 오차를 정확한 하차 지점으로 사용할 수 없습니다."))
            }
            _ = try GeoCoordinate(latitude: point.coordinate.latitude, longitude: point.coordinate.longitude)
        }
        self.points = points
    }

    public func makeStages(boundaries: [RecallRouteStageBoundary]) throws -> [RecallRouteStage] {
        try Task.checkCancellation()
        guard (1...min(64, points.count - 1)).contains(boundaries.count),
              boundaries.last?.endObservationID == points.last?.id else {
            throw Self.invalid(String(localized: "마지막 기록까지 빠짐없이 포함하는 이동 단계를 정해주세요."))
        }
        let indices = Dictionary(uniqueKeysWithValues: points.enumerated().map { ($0.element.id, $0.offset) })
        var start = 0, stages: [RecallRouteStage] = []
        for boundary in boundaries {
            try Task.checkCancellation()
            guard let end = indices[boundary.endObservationID], end > start else {
                throw Self.invalid(String(localized: "전환 기준은 현재 구간 안의 뒤쪽 기록이어야 합니다. 같은 기준을 반복할 수 없습니다."))
            }
            stages.append(RecallRouteStage(id: UUID(), mode: boundary.mode, observationIDs: points[start...end].map(\.id)))
            start = end
        }
        return stages
    }

    private static func invalid(_ detail: String) -> LibraryError {
        .temporal(String(localized: "이동 수단 구간을 나눌 수 없습니다. \(String(describing: detail))"))
    }
}
