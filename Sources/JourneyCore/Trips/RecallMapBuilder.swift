import Foundation

public enum RecallMapBuilder {
    /// Display profile, not a calibrated accuracy guarantee or a route-matching algorithm.
    /// Reuses the tested source/segment/gap validator; never implies flight association.
    public static func build(trip: TravelTrip, observations: [TrackObservation], routes: [JournalRouteSource],
        sourceWarnings: [String] = [], workers: Int = RoutingTuning.workers) throws -> RecallMapSnapshot {
        guard observations.count <= 100_000, routes.count <= 1000,
              Set(observations.map(\.id)).count == observations.count, Set(routes.map(\.id)).count == routes.count,
              observations.allSatisfy({ $0.timestamp.timeIntervalSince1970.isFinite }),
              routes.reduce(0, { $0 + $1.parts.reduce(0, { $0 + ($1.geometry?.count ?? 0) }) }) <= 200_000 else {
            throw LibraryError.temporal(String(localized: "지도 분량이 한도를 넘었습니다. 여행 기간이나 위치 자료를 나누어 확인하세요."))
        }
        let days = try TripRecallDay.days(for: trip)
        let relevant = observations.filter { !$0.origin.isPhotoEvidence && $0.timestamp >= trip.start && $0.timestamp <= trip.end }
        var layers: [RecallMapLayer] = [], gaps = 0, unknown = 0, multiDay = 0
        var unconnectedDrawnBoundaries = 0
        var unknownSpans: [RecallMapSnapshot.UnknownSpan] = []
        var warnings = sourceWarnings
        if observations.contains(where: { $0.origin.isPhotoEvidence }) {
            warnings.append(String(localized: "사진 촬영 위치와 직접 연결한 장소는 지점의 근거입니다. 촬영 순서를 실제 이동 선으로 그리지 않으며, 도로·교통망 경로를 추정 후보로 표시합니다."))
        }
        // One continuous recording is one line, even across local midnight: it breaks only where
        // the record itself breaks (a gap, a jump or a vague fix). Its display is split by each
        // record's time, so every day draws and frames only its own records.
        if relevant.count >= 2 {
            try Task.checkCancellation()
            for point in relevant { _ = try GeoCoordinate(latitude: point.coordinate.latitude, longitude: point.coordinate.longitude) }
            let result = try FlightGeometryBuilder.fromTrack(relevant, maximumGap: 120, maximumSpeed: 100, maximumAccuracy: 100)
            let byID = Dictionary(uniqueKeysWithValues: relevant.map { ($0.id, $0) })
            gaps += result.gaps.count
            for segment in result.segments {
                guard let firstID = segment.observationIDs.first, let lastID = segment.observationIDs.last,
                      let first = byID[firstID], let last = byID[lastID] else { continue }
                let times = segment.observationIDs.compactMap { byID[$0]?.timestamp }
                guard times.count == segment.geometry.count else { continue }
                layers += RecallMapLayer(id: "trace:\(firstID):\(lastID)", dayKey: nil, start: first.timestamp, end: last.timestamp,
                    geometry: segment.geometry, observationIDs: segment.observationIDs, kind: .sampleTrace,
                    title: String(localized: "위치 기록의 샘플 연결"), attribution: String(localized: "선택한 위치 자료 · 기록 사이의 실제 경로는 미확인"), licenseURL: nil,
                    pointTimes: times).dayParts(days)
            }
        }
        // Each route's lines are drawn on its own, in runs side by side, each run with its own day
        // formatter; they are taken here in the routes' order, so the layers, the counts and the first
        // route that fails (or the cancellation met before it) are what drawing them in turn gives.
        let width = routes.count < Self.minimumParallelRoutes ? 1 : max(1, workers)
        let part = max(Self.minimumParallelRoutes / 4, routes.count / (width * 4) + 1)
        let runs = ParallelWork.mapInOrder(Array(stride(from: 0, to: routes.count, by: part)), width: width) { start -> [Result<Drawn, any Error>] in
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: trip.timeZoneID); formatter.dateFormat = "yyyy-MM-dd"
            var drawn: [Result<Drawn, any Error>] = []
            for route in routes[start..<min(start + part, routes.count)] {
                drawn.append(Result { try Self.draw(route, formatter: formatter) })
                if case .failure = drawn[drawn.count - 1] { break }
            }
            return drawn
        }
        for outcome in runs.joined() {
            try Task.checkCancellation()
            let drawn = try outcome.get()
            if drawn.multiDay { multiDay += 1 }
            unknown += drawn.unknown
            unconnectedDrawnBoundaries += drawn.drawnBoundaries
            unknownSpans += drawn.unknownSpans
            layers += drawn.layers
        }
        if relevant.contains(where: { $0.origin != .timelineDerived && $0.accuracyMeters == nil }) {
            warnings.append(String(localized: "정확도 값이 없는 위치 기록이 포함되어 있습니다. 선의 표시 기준은 정확도 보장이 아닙니다."))
        }
        if multiDay > 0 { warnings.append(String(localized: "여러 날에 걸친 경로는 지점별 시각이 없어 일차별로 나누지 않습니다.")) }
        if unconnectedDrawnBoundaries > 0 {
            warnings.append(String(localized: "직접 그린 선 사이 \(String(describing: unconnectedDrawnBoundaries))곳의 이동은 미확인입니다. 연결선을 그리지 않습니다."))
        }
        return RecallMapSnapshot(layers: layers.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start },
            gapCount: gaps, unknownPartCount: unknown, multiDayRouteCount: multiDay, warnings: warnings, unknownSpans: unknownSpans)
    }

    /// What one route draws: its lines, and the parts of it that are not drawn.
    struct Drawn {
        var layers: [RecallMapLayer] = []
        var unknown = 0, drawnBoundaries = 0
        var multiDay = false
        var unknownSpans: [RecallMapSnapshot.UnknownSpan] = []
    }
    /// Fewer routes than this are drawn on the calling thread alone.
    static let minimumParallelRoutes = 32

    /// One route's lines, as `build` draws them: a function of the route alone.
    static func draw(_ route: JournalRouteSource, formatter: DateFormatter) throws -> Drawn {
        var drawn = Drawn()
        guard route.start.timeIntervalSince1970.isFinite, route.end.timeIntervalSince1970.isFinite, route.end >= route.start else {
            throw LibraryError.temporal(String(localized: "검토한 경로의 시간 범위를 확인할 수 없습니다."))
        }
        let startDay = formatter.string(from: route.start)
        let endDay = formatter.string(from: max(route.start, route.end.addingTimeInterval(-0.001)))
        let key: String? = startDay == endDay ? startDay : nil
        drawn.multiDay = key == nil
        var unscopedUnknown = 0
        let drawnBoundaries = route.unconnectedPinnedBoundaryCount
        drawn.unknown += drawnBoundaries
        unscopedUnknown += drawnBoundaries
        drawn.drawnBoundaries = drawnBoundaries
        for (index, part) in route.parts.enumerated() {
            let start = part.interval?.start ?? route.start, end = part.interval?.end ?? route.end
            guard start >= route.start, end <= route.end, start <= end else { throw LibraryError.temporal(String(localized: "경로의 세부 시각이 구간 안에 있지 않습니다.")) }
            // A leg of an owner-drawn route no road joined keeps its straight link, drawn as unconfirmed.
            let ownerLink = route.ownerRouteID != nil && part.state == .unknown && (part.geometry?.count ?? 0) >= 2
            guard part.state != .unknown || ownerLink, let geometry = part.geometry, geometry.count >= 2 else {
                drawn.unknown += 1
                if part.interval == nil { unscopedUnknown += 1 }
                else { drawn.unknownSpans.append(.init(start: start, end: end, count: 1, photoRailMovementID: route.photoRailMovementID)) }
                continue
            }
            let partStartDay = formatter.string(from: start)
            let partDay = partStartDay == formatter.string(from: max(start, end.addingTimeInterval(-0.001))) ? partStartDay : nil
            for coordinate in geometry { _ = try GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude) }
            let manualDrawing = route.kind == .pinnedConstraint && route.title == "직접 그린 경로"
            var layer = RecallMapLayer(id: route.ownerRouteID != nil ? "review:\(route.id):" + String(format: "%04d", index) : "review:\(route.id):\(index)",
                dayKey: partDay, start: start, end: end,
                geometry: geometry, observationIDs: part.railAccess?.observationIDs ?? route.observationIDs, kind: .reviewedHypothesis,
                title: part.railAccess?.title ?? part.taxiReference.map { String(localized: "\(String(describing: $0.airport)) 항공기 지상 이동 · 유도로 참고선") } ?? route.title,
                attribution: part.taxiReference != nil ? RecallManualRoutePart.TaxiReference.attribution :
                    route.ownerRouteID != nil ? route.attribution :
                    manualDrawing ? String(localized: "사용자 직접 입력") : (part.railAccess?.attribution ?? route.attribution),
                licenseURL: part.taxiReference != nil ? RecallManualRoutePart.TaxiReference.licenseURL :
                    route.ownerRouteID != nil ? route.licenseURL :
                    manualDrawing ? nil : (part.railAccess != nil ? part.railAccess?.licenseURL : route.licenseURL),
                roadProposalID: route.kind == .road ? route.proposalID : nil,
                roadMode: route.kind == .road ? RoadMode(rawValue: part.mode) : nil,
                manualMode: manualDrawing ? TravelMode(rawValue: part.mode) : nil,
                transportMode: [.transit, .flight, .transportNetwork].contains(route.kind) ? part.mode : nil, ferryPhotoWindow: route.ferryPhotoWindow,
                excursionRouteID: route.isExcursionRoute ? route.id : nil, ferryAnchorReviewID: route.ferryAnchorReviewID, photoRailMovementID: route.photoRailMovementID)
            layer.ownerRouteID = route.ownerRouteID
            layer.isUnconfirmedLink = ownerLink
            if ownerLink { layer.manualMode = nil }
            drawn.layers.append(layer)
        }
        if unscopedUnknown > 0 {
            drawn.unknownSpans.append(.init(start: route.start, end: route.end, count: unscopedUnknown))
        }
        return drawn
    }
}

/// One drawn line offered as the place for its day's label on the whole-trip map.
public struct RecallMapDayLabel: Identifiable, Equatable, Sendable {
    public let id: String
    public let dayNumber: Int
    public let start: Date
    public let coordinate: GeoCoordinate
    public init(id: String, dayNumber: Int, start: Date, coordinate: GeoCoordinate) {
        self.id = id; self.dayNumber = dayNumber; self.start = start; self.coordinate = coordinate
    }
}

extension RecallMapBuilder {
    /// Each day's label goes at the start of the day's first drawn line, whatever kind it is: a
    /// recorded track, a stored or road-matched route, a train ride or a link between photos.
    public static func dayLabels(_ lines: [RecallMapDayLabel]) -> [RecallMapDayLabel] {
        var first: [Int: RecallMapDayLabel] = [:]
        for line in lines where first[line.dayNumber].map({ (line.start, line.id) < ($0.start, $0.id) }) ?? true {
            first[line.dayNumber] = line
        }
        return first.values.sorted { ($0.start, $0.dayNumber) < ($1.start, $1.dayNumber) }
    }
}

/// One drawn line offered to the transport-mode runs: a road-matched hop, a train ride, a flight
/// arc, a stored route. `mode` is nil for a line whose mode is not known (a link between photos, an
/// unknown gap, the short join from a photo to a route that starts away from it). A 기타 move's line
/// (`ownerNamed`, `RecallOtherMode`) keeps `.unknown`: the owner said how it went, so it is a run of its
/// own, never a gap a neighbouring run joins across.
public struct RecallModeSegment: Equatable, Sendable {
    public let id: String
    public let mode: TravelMode?
    public let dayKey: String?
    public let start: Date
    public let end: Date
    public let geometry: [GeoCoordinate]
    public init(id: String, mode: TravelMode?, dayKey: String?, start: Date, end: Date, geometry: [GeoCoordinate], ownerNamed: Bool = false) {
        self.id = id; self.mode = mode == .unknown && !ownerNamed ? nil : mode; self.dayKey = dayKey
        self.start = start; self.end = end; self.geometry = geometry
    }
}

/// Consecutive lines of one mode on one day, joined: where its extent starts and ends, and what it
/// covers.
public struct RecallModeRun: Identifiable, Equatable, Sendable {
    public let id: String
    public let mode: TravelMode
    public let dayKey: String?
    public let start: Date
    public let end: Date
    public let meters: Double
    public let segmentIDs: [String]
    public let parts: [[GeoCoordinate]]
    /// Halfway along the run's drawn length.
    public let midpoint: GeoCoordinate
    public let first: GeoCoordinate
    public let last: GeoCoordinate
    /// Direction of travel at each end, in degrees clockwise from north on the (Mercator) map.
    public let startHeading: Double
    public let endHeading: Double
}

extension RecallMapBuilder {
    /// Joins time-ordered lines into runs of one mode. A run breaks at a change of mode or day, at a
    /// pause longer than `maximumGap`, where the next line starts more than `maximumJump` metres from
    /// where the run stopped, or at a line of unknown mode longer than `maximumJump`. A shorter line of
    /// unknown mode between two lines of the run (the join from a route's end to a photo and on to the
    /// next route) bridges it and belongs to the run. The same rule for every region.
    public static func modeRuns(_ segments: [RecallModeSegment], maximumGap: TimeInterval = 20 * 60,
        maximumJump: Double = 500) -> [RecallModeRun] {
        typealias Open = (mode: TravelMode, dayKey: String?, start: Date, end: Date, ids: [String], parts: [[GeoCoordinate]])
        var runs: [RecallModeRun] = []
        var open: Open?
        // Short lines of unknown mode since the run's last line, kept until the next line shows whether
        // the run goes on across them.
        var bridge: (ids: [String], parts: [[GeoCoordinate]], meters: Double) = ([], [], 0)
        func close() {
            if let current = open, let run = makeRun(current.mode, current.dayKey, current.start, current.end, current.ids, current.parts) {
                runs.append(run)
            }
            open = nil
            bridge = ([], [], 0)
        }
        for segment in segments.sorted(by: { ($0.start, $0.end, $0.id) < ($1.start, $1.end, $1.id) }) {
            guard segment.geometry.count >= 2, segment.end >= segment.start else { continue }
            guard let mode = segment.mode else {
                guard open != nil else { continue }
                bridge.meters += zip(segment.geometry, segment.geometry.dropFirst()).reduce(0) { $0 + GeoMath.distance($1.0, $1.1) }
                bridge.ids.append(segment.id); bridge.parts.append(segment.geometry)
                // A long line without a known mode interrupts the run it falls inside.
                if bridge.meters > maximumJump { close() }
                continue
            }
            if var current = open, current.mode == mode, current.dayKey == segment.dayKey,
               segment.start.timeIntervalSince(current.end) <= maximumGap,
               let stop = current.parts.last?.last, let first = segment.geometry.first, GeoMath.distance(stop, first) <= maximumJump {
                current.end = max(current.end, segment.end)
                current.ids += bridge.ids + [segment.id]
                current.parts += bridge.parts + [segment.geometry]
                bridge = ([], [], 0)
                open = current
            } else {
                close()
                open = (mode, segment.dayKey, segment.start, segment.end, [segment.id], [segment.geometry])
            }
        }
        close()
        return runs
    }

    private static func makeRun(_ mode: TravelMode, _ dayKey: String?, _ start: Date, _ end: Date, _ ids: [String],
        _ parts: [[GeoCoordinate]]) -> RecallModeRun? {
        guard let id = ids.first, let first = parts.first?.first, let last = parts.last?.last else { return nil }
        let edges = parts.flatMap { part in zip(part, part.dropFirst()).map { (a: $0, b: $1, length: GeoMath.distance($0, $1)) } }
        let meters = edges.reduce(0) { $0 + $1.length }
        var midpoint = first
        var remaining = meters / 2
        for edge in edges {
            if remaining <= edge.length, edge.length > 0 { midpoint = interpolate(edge.a, edge.b, remaining / edge.length); break }
            remaining -= edge.length
            midpoint = edge.b
        }
        let startEdge = edges.first { $0.length > 0 }, endEdge = edges.last { $0.length > 0 }
        return RecallModeRun(id: "\(mode.rawValue):\(id)", mode: mode, dayKey: dayKey, start: start, end: end, meters: meters,
            segmentIDs: ids, parts: parts, midpoint: midpoint, first: first, last: last,
            startHeading: startEdge.map { heading($0.a, $0.b) } ?? 0, endHeading: endEdge.map { heading($0.a, $0.b) } ?? 0)
    }

    private static func interpolate(_ a: GeoCoordinate, _ b: GeoCoordinate, _ fraction: Double) -> GeoCoordinate {
        var deltaLongitude = b.longitude - a.longitude
        while deltaLongitude > 180 { deltaLongitude -= 360 }
        while deltaLongitude < -180 { deltaLongitude += 360 }
        var longitude = a.longitude + deltaLongitude * fraction
        while longitude > 180 { longitude -= 360 }
        while longitude < -180 { longitude += 360 }
        let latitude = a.latitude + (b.latitude - a.latitude) * fraction
        return (try? GeoCoordinate(latitude: latitude, longitude: longitude)) ?? a
    }

    private static func heading(_ a: GeoCoordinate, _ b: GeoCoordinate) -> Double {
        let radians = Double.pi / 180
        var deltaLongitude = b.longitude - a.longitude
        while deltaLongitude > 180 { deltaLongitude -= 360 }
        while deltaLongitude < -180 { deltaLongitude += 360 }
        let y1 = asinh(tan(min(85.05112878, max(-85.05112878, a.latitude)) * radians))
        let y2 = asinh(tan(min(85.05112878, max(-85.05112878, b.latitude)) * radians))
        return atan2(deltaLongitude * radians, y2 - y1) / radians
    }
}
