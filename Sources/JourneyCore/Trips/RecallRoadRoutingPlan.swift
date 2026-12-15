import Foundation

/// A bounded per-interval work plan, not a determination of actual transport mode.
public struct RecallRoadRoutingPlan: Sendable {
    public let tasks: [RecallRoadRoutingTask]
    public let nearbyIntervalCount: Int
    public let unresolvedIntervalCount: Int
    public let skipped: [RecallRoadRoutingSkip]
    public let assumptions: [String]
    /// Moves read as the aircraft taxiing next to a flight: the map draws them as part of that flight.
    public let taxiing: Set<UUID>
    /// Moves the map draws as a flight: long and fast on their own, or cabin samples joined to one.
    public let flying: Set<UUID>
    /// Moves over in less than `RouteFirstParameters.modeChangeRideSeconds` all of whose positions lie in
    /// one walk of the trip (`RouteFirstJourneys.walkedSteps`): each is tried on foot whatever its own
    /// pace, and opens as a walk (`RecallOnlineRoadPlan.openingMode`).
    public let walking: Set<UUID>
    public static let selectionAssumptions = [
        String(localized: "첫 지점에서 100m 이내만 있는 구간은 가까운 촬영 구간으로 분류합니다. 실제 체류·이동의 확정이 아닙니다."),
        String(localized: "검토해 지정한 수단을 먼저 사용합니다. 미지정 구간은 도보·차량 후보를 비교합니다. 시간 내 가능하다는 조건은 실제 교통수단의 증명이 아닙니다."),
        String(localized: "6시간을 넘는 기록 공백은 중간 활동을 알 수 없어 자동 도로 경로로 채우지 않습니다. 구간을 나누거나 별도 근거를 검토하세요."),
        String(localized: "양 끝을 넉넉하게 보정해도 기록 시간 안에 도로 계산 기준으로 도달할 수 없으면 시각·위치 또는 다른 이동 수단의 근거를 먼저 확인합니다."),
        String(localized: "범위가200m를 넘는 직접 연결한 장소·검토한 사진 위치는 정확한 기준점이 아니므로 그 구간을 자동 경로로 채우지 않습니다. 그 위치를 무시한 우회 경로도 만들지 않습니다."),
        String(localized: "검토한 위치 제안은 원시 GPX·Timeline 위치 기록과 계산 조건으로 검증한 추정입니다. 사진 GPS 측정이나 실제 촬영 위치·이동의 확정이 아닙니다."),
        String(localized: "원시 기록이 검토한 사진 위치와 같은 시각·1m 이내의 단일 지점뿐이면 그 위치의 근거로 보관합니다. 전체 이동 트랙으로 해석하지 않습니다. 위치가 다르거나 오차가200m를 넘으면 이 규칙을 적용하지 않습니다."),
        String(localized: "사진 사이에 연결된 GPX·Timeline 원시 위치 기록이 있으면 경유점으로 사용합니다. 출발·도착 시각의 가장 가까운 기록이120초·200m 이내여야 하며 동률 위치가 다르면 미확인입니다. 여행 기간 밖의 기록은 사용하지 않습니다."),
        String(localized: "위치 기록의 공백10분·정확도200m·지점 간 속도70m/s 기준을 넘거나 여러 출처가 겹치면 미확인입니다. Timeline의 장소·이동 해석을 GPS 경유점으로 바꾸지 않습니다."),
        String(localized: "위치가 부족하거나 2,000지점을 넘는 구간, 철도·항공만 가능한 구간은 추가 자료와 별도 검토가 필요합니다.")]
    public init(workspace: TripWorkspace) throws {
        try self.init(workspace: workspace, acceptedModes: [:])
    }

    /// `aircraftOnGround`: capture times of photos read as an aircraft on the ground, for taxiing.
    /// `airports`: the trip's airports, so a short flight between two of them is a flight (`TaxiHops.isAirportFlight`).
    /// `routeFirst` and `ownerPositions` read the trip's walks as route-first does (`RouteFirstJourneys.walkedSteps`):
    /// its parameters, and the positions the owner set or trusts, which are never weak.
    init(workspace: TripWorkspace, acceptedModes: [UUID: TravelMode], aircraftOnGround: [Date] = [], airports: FlightAirports? = nil,
         routeFirst parameters: RouteFirstParameters = .init(), ownerPositions: Set<UUID> = []) throws {
        guard !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis else {
            throw LibraryError.temporal(String(localized: "현재 사진·위치 자료로 먼저 동선을 정리하세요."))
        }
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        var requests: [RecallRoadRoutingTask] = [], nearby = 0, unresolved = 0
        var skipped: [RecallRoadRoutingSkip] = []
        // An aircraft taxiing to or from the runway is part of its flight, not a drive.
        // On a trip the owner says had no flight, nothing is read as an aircraft.
        let flew = !workspace.unusedModes.contains(.flight)
        // The taxi runs and the flights are read on helper threads while the walks are read here: the
        // three passes read only the trip, never one another. A short trip reads them here in turn.
        let movements = analysis.movements
        let width = movements.count < Self.minimumParallelMovements ? 1 : RoutingTuning.workers
        let taxiingWork = ParallelWork.started(width: width) { () -> Set<UUID> in
            flew ? TaxiHops.movementIDs(movements, observations: byID, groundScenes: aircraftOnGround, airports: airports) : []
        }
        let flyingWork = ParallelWork.started(width: width) { () -> Set<UUID> in
            flew ? TaxiHops.flyingMovementIDs(movements, observations: byID, airports: airports) : []
        }
        // A hop over in less time than a ride takes (`modeChangeRideSeconds`), inside a walk: its pace is
        // the jitter of two coarse fixes. A longer hop keeps the pace it was covered at.
        let walks = RouteFirstJourneys.walkedSteps(workspace.observations, stays: Set(analysis.visits.flatMap(\.pointIDs)),
            exempt: ownerPositions, parameters: parameters)
        let taxiing = taxiingWork.join()
        var walking = Set<UUID>()
        for movement in analysis.movements where movement.end.timeIntervalSince(movement.start) < parameters.modeChangeRideSeconds {
            if let first = movement.pointIDs.first, let walk = walks[first], movement.pointIDs.allSatisfy({ walks[$0] == walk }) {
                walking.insert(movement.id)
            }
        }
        for movement in analysis.movements {
            try Task.checkCancellation()
            let points = movement.pointIDs.compactMap { byID[$0] }.sorted { $0.timestamp < $1.timestamp }
            switch Self.outcome(movement, points: points, selected: acceptedModes[movement.id], taxiing: taxiing.contains(movement.id),
                                inWalk: walking.contains(movement.id)) {
            case .tasks(let tasks): requests += tasks
            case .skipped(.nearby): nearby += 1; skipped.append(.init(movementID: movement.id, reason: .nearby))
            case .skipped(let reason): unresolved += 1; skipped.append(.init(movementID: movement.id, reason: reason))
            }
        }
        tasks = requests; nearbyIntervalCount = nearby; unresolvedIntervalCount = unresolved
        self.skipped = skipped
        self.taxiing = taxiing
        self.walking = walking
        // A day the owner says had no flight draws none either.
        let grounded = Set(analysis.movements.filter { workspace.unusedModes(from: $0.start, to: $0.end).contains(.flight) }.map(\.id))
        flying = flew ? flyingWork.join().subtracting(grounded) : []
        assumptions = Self.selectionAssumptions
    }

    /// Trips with fewer moves than this read their taxi runs, flights and walks on the calling thread alone.
    static let minimumParallelMovements = 32

    enum Outcome { case tasks([RecallRoadRoutingTask]), skipped(RecallRoadRoutingSkip.Reason) }

    /// Whether no road joins two positions in the time between them (`.roadTimeConflict`): the straight
    /// distance is only a lower bound, so a kilometre at each end is left for snapping and the positions'
    /// reported error is taken off, and what remains is still farther than the fastest drive goes. Also
    /// one condition of a short flight between two airports (`TaxiHops.isAirportFlight`).
    public static func roadIsTooSlow(meters: Double, seconds: TimeInterval, errorMeters: Double = 0) -> Bool {
        meters - 2_000 - errorMeters > RoadRouter.maximumDrivingMetersPerSecond * seconds
    }

    /// What the plan does with one move: the routing tasks it asks for, or why it leaves the move out.
    /// `points` are the move's observations in time order; `selected` is the mode the owner saved;
    /// `inWalk`: the move lies in one walk of the trip, so it is tried on foot as well.
    static func outcome(_ movement: MovementCandidate, points: [TrackObservation], selected: TravelMode?, taxiing: Bool,
                        inWalk: Bool = false) -> Outcome {
        if points.count == Set(movement.pointIDs).count, points.count > 2000 { return .skipped(.tooManyPoints) }
        guard points.count == Set(movement.pointIDs).count, points.count >= 2,
              let first = points.first, let last = points.last, last.timestamp > first.timestamp,
              points.allSatisfy({ $0.origin != .timelineDerived }) else { return .skipped(.insufficientEvidence) }
        // An uncertain position is no anchor for a lookup through the move's points, chosen mode or
        // not: a mode the owner saves joins the move's two ends instead (`acceptsForcedMode`).
        guard !points.contains(where: TripAnalyzer.isUncertainPhotoCorrection) else { return .skipped(.uncertainLocation) }
        // A mode the owner chose for the hop overrides the automatic exclusions below: the owner has
        // seen the gap and still says how it was travelled.
        let chosen = selected != nil
        if !chosen, movement.kind == .gap, last.timestamp.timeIntervalSince(first.timestamp) > 6 * 3600 { return .skipped(.longGap) }
        guard points.contains(where: { GeoMath.distance(first.coordinate, $0.coordinate) > 100 }) else { return .skipped(.nearby) }
        if roadIsTooSlow(meters: GeoMath.distance(first.coordinate, last.coordinate), seconds: last.timestamp.timeIntervalSince(first.timestamp),
                         errorMeters: max(0, first.accuracyMeters ?? 0) + max(0, last.accuracyMeters ?? 0)) {
            return .skipped(.roadTimeConflict)
        }
        if !chosen, taxiing { return .skipped(.nonRoadOnly) }
        if let selected {
            return selected.recallRoadMode.map { .tasks([.init(movementID: movement.id, mode: $0)]) } ?? .skipped(.nonRoadOnly)
        }
        var tasks: [RecallRoadRoutingTask] = []
        if movement.kind == .gap || movement.modeAlternatives.contains(.walking) || inWalk { tasks.append(.init(movementID: movement.id, mode: .walking)) }
        // A move whose speed bands list neither a walk nor a drive still fits a road in its time (checked
        // above), so it is tried as a drive; a jump at that speed is more often a late position than
        // a vehicle off the roads. Only the aircraft's own taxi run is left off the roads.
        if movement.kind == .gap || movement.modeAlternatives.contains(.road) || !movement.modeAlternatives.contains(.walking) {
            tasks.append(.init(movementID: movement.id, mode: .driving))
        }
        return .tasks(tasks)
    }

    /// The modes among `choices` that, once the owner saves one for this move, draw it on the map, by
    /// the same rules the directions' plan follows: a walk, drive or ride the plan routes, a train,
    /// flight or ferry drawn on this Mac, or (for a move the rules leave out over a long gap, a jump
    /// too fast for roads, an uncertain or too thin record) the move's two ends joined with the saved
    /// mode (see `RecallOnlineRoadPlan.acceptsForcedMode`). Empty for a move a saved mode would not
    /// draw, such as one recorded densely enough to keep its own track. `points` are the move's
    /// observations, in any order. On this Mac a move left
    /// out for an uncertain position has its road found between its two ends, within the snap distance
    /// of that position.
    public static func drawnChoices(for movement: MovementCandidate, points: [TrackObservation], choices: [TravelMode]) -> Set<TravelMode> {
        let ordered = points.sorted { $0.timestamp < $1.timestamp }
        // More waypoints than one lookup takes: the recorded track is kept as it is.
        if ordered.count > 129, ordered.contains(where: { $0.origin.isTrackEvidence }) { return [] }
        return Set(choices.filter { mode in
            switch outcome(movement, points: ordered, selected: mode, taxiing: false) {
            case .tasks(let tasks): !tasks.isEmpty
            // A saved train, flight or ferry stays in the directions' list though the road plan leaves it out.
            case .skipped(let reason):
                ([.nonRoadOnly, .roadTimeConflict].contains(reason) && [.rail, .flight, .ferry].contains(mode))
                    || (RecallUnknownHopText.choices.contains(mode)
                        && RecallOnlineRoadPlan.acceptsForcedMode(points: points, pointCount: movement.pointIDs.count, skip: reason))
            }
        })
    }
}
