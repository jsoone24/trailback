import Foundation

public enum RecallRouteDrawing {
    /// A local three-point filter: preserve endpoints and do not average across the date line.
    public static func smoothed(_ points: [GeoCoordinate]) -> [GeoCoordinate] {
        points.enumerated().map { i, p in
            guard i > 0, i + 1 < points.count else { return p }
            let a = points[i - 1], b = points[i + 1]
            guard abs(a.longitude - p.longitude) < 180, abs(b.longitude - p.longitude) < 180 else { return p }
            return (try? GeoCoordinate(latitude: (a.latitude + 2 * p.latitude + b.latitude) / 4,
                longitude: (a.longitude + 2 * p.longitude + b.longitude) / 4)) ?? p
        }
    }
}

/// A human route constraint, deliberately not a TrackObservation or photo geotag.
public struct RecallRoutePin: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let coordinate: GeoCoordinate
    public let afterObservationID: UUID?
    public init(id: UUID = UUID(), title: String, coordinate: GeoCoordinate, afterObservationID: UUID?) {
        self.id = id; self.title = title; self.coordinate = coordinate; self.afterObservationID = afterObservationID
    }
}

public struct RecallRouteWaypoint: Identifiable, Codable, Equatable, Sendable {
    public enum Basis: String, Codable, Sendable {
        case sourceObservation, humanConstraint
        /// A recorded position the road match moved onto a neighbouring road (`RoadSideCorrection`): inferred.
        case inferredRoadPosition
    }
    public let id: UUID
    public let coordinate: GeoCoordinate
    public let time: Date?
    public let basis: Basis
}

public struct RecallPinnedRouteSpec: Codable, Equatable, Sendable {
    public enum Provider: String, Codable, Sendable { case localNetwork, appleDisplayOnly, manualDrawing }
    public let pins: [RecallRoutePin]
    public let ignoredObservationIDs: [UUID]
    public let exclusions: [RouteExclusionArea]
    public let mode: TravelMode
    public let provider: Provider
    public let datasetID: UUID?
    public let maximumSnapDistance: Double
    public let drawing: [GeoCoordinate]?
    public let drawingParts: [RecallManualRoutePart]?

    public init(pins: [RecallRoutePin], ignoredObservationIDs: [UUID], exclusions: [RouteExclusionArea], mode: TravelMode,
        provider: Provider, datasetID: UUID? = nil, maximumSnapDistance: Double = 100, drawing: [GeoCoordinate]? = nil,
        drawingParts: [RecallManualRoutePart]? = nil) {
        self.pins = pins; self.ignoredObservationIDs = ignoredObservationIDs; self.exclusions = exclusions
        self.mode = mode; self.provider = provider; self.datasetID = datasetID; self.maximumSnapDistance = maximumSnapDistance; self.drawing = drawing; self.drawingParts = drawingParts
    }
    public func waypoints(input: RecallRouteStageInput) throws -> [RecallRouteWaypoint] {
        guard (2...64).contains(pins.count), Set(pins.map(\.id)).count == pins.count,
              pins.first?.afterObservationID == nil, pins.last?.afterObservationID == input.points.last?.id,
              ignoredObservationIDs.count == Set(ignoredObservationIDs).count,
              Set(ignoredObservationIDs).isSubset(of: Set(input.points.map(\.id))),
              exclusions.count <= 16, maximumSnapDistance.isFinite, (0...1000).contains(maximumSnapDistance),
              [.walking, .cycling, .road, .rail, .ferry].contains(mode),
              provider != .appleDisplayOnly || [.walking, .cycling, .road].contains(mode) else {
            throw LibraryError.temporal(String(localized: "출발·도착 핀과 수단·자료·제약에서 제외할 원래 지점을 확인하세요."))
        }
        try exclusions.forEach { try $0.validate() }
        let indices = Dictionary(uniqueKeysWithValues: input.points.enumerated().map { ($0.element.id, $0.offset) })
        var previous = -1
        for pin in pins {
            _ = try GeoCoordinate(latitude: pin.coordinate.latitude, longitude: pin.coordinate.longitude)
            guard !pin.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, pin.title.count <= 200,
                  !exclusions.contains(where: { $0.contains(pin.coordinate) }) else {
                throw LibraryError.temporal(String(localized: "핀 이름을 입력하고 제외 구역 밖에 핀을 놓으세요."))
            }
            let position: Int
            if let id = pin.afterObservationID {
                guard let index = indices[id] else { throw LibraryError.temporal(String(localized: "경유 핀의 삽입 기준이 현재 이동 구간에 없습니다.")) }
                position = index
            } else { position = -1 }
            guard position >= previous else { throw LibraryError.temporal(String(localized: "핀을 원래 기록 순서에 맞춰 배치하세요.")) }
            previous = position
        }
        let ignored = Set(ignoredObservationIDs), groups = Dictionary(grouping: pins, by: \.afterObservationID)
        var result = (groups[nil] ?? []).map { RecallRouteWaypoint(id: $0.id, coordinate: $0.coordinate, time: nil, basis: .humanConstraint) }
        for point in input.points {
            if !ignored.contains(point.id) {
                guard !exclusions.contains(where: { $0.contains(point.coordinate) }) else {
                    throw LibraryError.temporal(String(localized: "원래 위치 기록이 제외 구역 안에 있습니다. 잘못된 GPS라면 해당 지점을 명시적으로 제약에서 제외하거나 위치를 보정하세요. 원본은 보존합니다."))
                }
                result.append(.init(id: point.id, coordinate: point.coordinate, time: point.timestamp, basis: .sourceObservation))
            }
            result += (groups[point.id] ?? []).map { .init(id: $0.id, coordinate: $0.coordinate, time: nil, basis: .humanConstraint) }
        }
        guard result.count <= 2000, Set(result.map(\.id)).count == result.count else {
            throw LibraryError.temporal(String(localized: "기존 위치와 핀을 합쳐2,000지점 이하로 구간을 나누세요. 같은 식별자를 원래 기록과 핀에 함께 사용할 수 없습니다."))
        }
        return result
    }
}
