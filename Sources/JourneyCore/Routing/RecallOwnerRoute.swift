import Foundation

/// A route the owner drew on the day map, from one photo to a later photo of the same day: the points
/// they clicked and, between each two, the line the app found along the stored roads (or a straight
/// line where they asked for one, or a faint unknown link where no road joined them). Kept as an
/// append-only chain of revisions with one `routeID`; a retraction is a revision too.
///
/// It is an owner correction: maps draw it over the automatic lines for its time. It says where the
/// owner remembers going, not that any sensor recorded it.
public struct RecallOwnerRoute: Identifiable, Codable, Equatable, Sendable {
    public struct Leg: Codable, Equatable, Sendable {
        /// How the leg's line was made: along stored roads, as the straight line asked for, or as a
        /// straight link because no road joined its two points (an unknown connection).
        public enum Basis: String, Codable, Sendable { case roads, straight, unrouted }
        /// The mode asked for: walking, road or cycling; `.unknown` for a straight leg.
        public let mode: TravelMode
        public let basis: Basis
        /// The line, from the leg's first waypoint exactly to its second.
        public let geometry: [GeoCoordinate]
        /// The stored road area a `.roads` leg was found in.
        public let datasetID: UUID?
        public let datasetDigest: String?
        /// A `.roads` leg whose first (last) point lies where no road open to its mode reaches (inside an
        /// airport, out on the water): its first (last) segment is the straight piece from that point to
        /// where the leg meets its road, an unknown connection rather than part of the road. Nil is false.
        public let offRoadStart: Bool?
        public let offRoadEnd: Bool?
        public init(mode: TravelMode, basis: Basis, geometry: [GeoCoordinate], datasetID: UUID? = nil, datasetDigest: String? = nil,
                    offRoadStart: Bool = false, offRoadEnd: Bool = false) {
            self.mode = mode; self.basis = basis; self.geometry = geometry
            self.datasetID = datasetID; self.datasetDigest = datasetDigest
            // The road keeps two points of its own between the off-road pieces.
            let ends = basis == .roads && geometry.count >= 2 + (offRoadStart ? 1 : 0) + (offRoadEnd ? 1 : 0)
            self.offRoadStart = ends && offRoadStart ? true : nil
            self.offRoadEnd = ends && offRoadEnd ? true : nil
        }
        /// The line split into the pieces the maps draw: an off-road piece at either end as an unknown
        /// link, the rest as found. Every piece has at least two points.
        public var pieces: [(geometry: [GeoCoordinate], onRoad: Bool)] {
            let start = offRoadStart == true ? 1 : 0, end = geometry.count - 1 - (offRoadEnd == true ? 1 : 0)
            guard basis == .roads, start < end else { return [(geometry, basis == .roads)] }
            var result: [(geometry: [GeoCoordinate], onRoad: Bool)] = []
            if start == 1 { result.append((Array(geometry[0...1]), false)) }
            result.append((Array(geometry[start...end]), true))
            if end < geometry.count - 1 { result.append((Array(geometry[end...]), false)) }
            return result
        }
        public static func straight(_ from: GeoCoordinate, _ to: GeoCoordinate) -> Leg {
            Leg(mode: .unknown, basis: .straight, geometry: [from, to])
        }
        /// No road joined the two points for `mode`; the mode asked for is kept so a later edit tries again.
        public static func unrouted(_ from: GeoCoordinate, _ to: GeoCoordinate, mode: TravelMode) -> Leg {
            Leg(mode: mode, basis: .unrouted, geometry: [from, to])
        }
        public var lengthMeters: Double {
            zip(geometry, geometry.dropFirst()).reduce(0) { $0 + GeoMath.distance($1.0, $1.1) }
        }
    }

    public let id: UUID
    public let routeID: UUID
    public let tripID: UUID
    public let startPhotoID: UUID
    public let endPhotoID: UUID
    /// Start, the clicked points, end.
    public let waypoints: [GeoCoordinate]
    public let legs: [Leg]
    public let createdAt: Date
    public let supersedesID: UUID?
    public let isRetracted: Bool
    public let method: String

    public static let methodVersion = "owner-drawn-route-v1"
    public static let entityKind = "recallOwnerRoute"
    /// The title its map source carries, the same as the earlier hand drawings, so every map styles it alike.
    public static let title = "직접 그린 경로"
    public static let reason = "지도에서 직접 그림"
    public static let retractReason = "자동 경로로 되돌림"
    public static let replacedReason = "겹치는 새 경로로 대체"
    public static let maximumWaypoints = 202
    public static let maximumLegPoints = 20_000
    public static let maximumPoints = 50_000

    public init(id: UUID = UUID(), routeID: UUID, tripID: UUID, startPhotoID: UUID, endPhotoID: UUID, waypoints: [GeoCoordinate],
                legs: [Leg], createdAt: Date = Date(), supersedesID: UUID?, isRetracted: Bool = false, method: String = Self.methodVersion) {
        self.id = id; self.routeID = routeID; self.tripID = tripID
        self.startPhotoID = startPhotoID; self.endPhotoID = endPhotoID
        self.waypoints = waypoints; self.legs = legs; self.createdAt = createdAt
        self.supersedesID = supersedesID; self.isRetracted = isRetracted; self.method = method
    }

    /// The same route as a new revision of its chain.
    func revision(supersedes previous: UUID?, retracted: Bool) -> RecallOwnerRoute {
        RecallOwnerRoute(routeID: routeID, tripID: tripID, startPhotoID: startPhotoID, endPhotoID: endPhotoID,
            waypoints: waypoints, legs: legs, supersedesID: previous, isRetracted: retracted, method: method)
    }

    public func validate() throws {
        func invalid(_ message: String) -> LibraryError { .temporal(String(localized: "직접 그린 경로를 저장할 수 없습니다. \(String(describing: message))")) }
        guard startPhotoID != endPhotoID else { throw invalid(String(localized: "출발 사진과 도착 사진이 같습니다.")) }
        guard (2...Self.maximumWaypoints).contains(waypoints.count), legs.count == waypoints.count - 1 else {
            throw invalid(String(localized: "점은 \(String(describing: Self.maximumWaypoints - 2))개까지 찍을 수 있습니다."))
        }
        var total = 0
        for (index, leg) in legs.enumerated() {
            guard (2...Self.maximumLegPoints).contains(leg.geometry.count) else { throw invalid(String(localized: "한 구간의 선이 너무 깁니다.")) }
            guard leg.geometry.first == waypoints[index], leg.geometry.last == waypoints[index + 1] else {
                throw invalid(String(localized: "구간의 끝이 찍은 점과 맞지 않습니다."))
            }
            switch leg.basis {
            case .roads:
                guard leg.datasetID != nil, leg.datasetDigest?.isEmpty == false, [.walking, .cycling, .road].contains(leg.mode) else {
                    throw invalid(String(localized: "도로 구간의 출처를 확인할 수 없습니다."))
                }
                let offRoad = (leg.offRoadStart == true ? 1 : 0) + (leg.offRoadEnd == true ? 1 : 0)
                guard leg.geometry.count >= 2 + offRoad else { throw invalid(String(localized: "도로 구간의 형상이 맞지 않습니다.")) }
            case .straight, .unrouted:
                guard leg.geometry.count == 2, leg.datasetID == nil else { throw invalid(String(localized: "직선 구간의 형상이 맞지 않습니다.")) }
            }
            total += leg.geometry.count
        }
        guard total <= Self.maximumPoints else { throw invalid(String(localized: "선의 점이 너무 많습니다.")) }
        for point in waypoints + legs.flatMap(\.geometry) {
            guard point.latitude.isFinite, point.longitude.isFinite, (-90...90).contains(point.latitude),
                  (-180...180).contains(point.longitude) else { throw invalid(String(localized: "좌표가 올바르지 않습니다.")) }
        }
        guard createdAt.timeIntervalSince1970.isFinite else { throw invalid(String(localized: "저장 시각이 올바르지 않습니다.")) }
    }

    /// Road legs thinned to points that matter at map scale: no dropped point lies more than two metres
    /// off the line kept, and every leg keeps its two ends.
    public static func simplified(_ legs: [Leg]) -> [Leg] {
        legs.map { leg in
            guard leg.basis == .roads, leg.geometry.count > 2 else { return leg }
            // An off-road piece keeps the point where it meets the road.
            let pieces = leg.pieces
            var geometry: [GeoCoordinate] = []
            for piece in pieces {
                let line = piece.onRoad ? RecallLineSimplifier.simplify(piece.geometry, tolerance: 2) : piece.geometry
                geometry += geometry.last == line.first ? Array(line.dropFirst()) : line
            }
            return Leg(mode: leg.mode, basis: leg.basis, geometry: geometry, datasetID: leg.datasetID, datasetDigest: leg.datasetDigest,
                offRoadStart: leg.offRoadStart == true, offRoadEnd: leg.offRoadEnd == true)
        }
    }
}

/// Which spans of time an owner route takes over from the automatic lines.
public enum RecallOwnerRouteCoverage {
    /// True when `[start, end]` lies inside a span (within a second), or overlaps one for at least half
    /// of its own duration. A zero-length interval counts only when it lies inside a span.
    public static func covers(start: Date, end: Date, spans: [DateInterval]) -> Bool {
        guard end >= start else { return false }
        let duration = end.timeIntervalSince(start)
        return spans.contains { span in
            if start >= span.start.addingTimeInterval(-1) && end <= span.end.addingTimeInterval(1) { return true }
            guard duration > 0 else { return false }
            let overlap = min(end, span.end).timeIntervalSince(max(start, span.start))
            return overlap >= duration / 2
        }
    }
    /// True when `[start, end]` lies inside a span, within a second.
    public static func inside(start: Date, end: Date, spans: [DateInterval]) -> Bool {
        spans.contains { start >= $0.start.addingTimeInterval(-1) && end <= $0.end.addingTimeInterval(1) }
    }
    /// True when `[start, end]` shares more than `seconds` of time with a span.
    public static func touches(start: Date, end: Date, spans: [DateInterval], moreThan seconds: TimeInterval = 0) -> Bool {
        spans.contains { min(end, $0.end).timeIntervalSince(max(start, $0.start)) > seconds }
    }

    /// What the map's lines stand for when the photo links are worked out: each line its own stretch,
    /// except the legs of one owner route, which follow one another over the route's one span and stand
    /// for it together, joined to the photos only where the whole route starts and ends.
    public static func connectorCovers(_ layers: [RecallMapLayer]) -> [RecallConnectorBuilder.Cover] {
        var covers: [RecallConnectorBuilder.Cover] = []
        var owned: [UUID: [RecallMapLayer]] = [:], order: [UUID] = []
        for layer in layers where layer.geometry.count >= 2 {
            guard let id = layer.ownerRouteID else {
                covers.append(.init(start: layer.start, end: layer.end, first: layer.geometry[0], last: layer.geometry[layer.geometry.count - 1]))
                continue
            }
            if owned[id] == nil { order.append(id) }
            owned[id, default: []].append(layer)
        }
        for id in order {
            let legs = ownerLegsInOrder(owned[id] ?? [])
            guard let first = legs.first, let last = legs.last else { continue }
            covers.append(.init(start: legs.map(\.start).min() ?? first.start, end: legs.map(\.end).max() ?? last.end,
                first: first.geometry[0], last: last.geometry[last.geometry.count - 1]))
        }
        return covers
    }

    /// The legs of one owner route in their drawn order (their ids end in the zero-padded leg number).
    public static func ownerLegsInOrder(_ layers: [RecallMapLayer]) -> [RecallMapLayer] {
        layers.sorted { $0.id < $1.id }
    }
}
