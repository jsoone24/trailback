import Foundation

/// Deterministic review suggestions, not a detector of actual boarding or geometry.
/// LibrarySession must verify provider source bytes before supplying interpretations.
public struct RecallRouteModeSuggestions: Sendable {
    public static let methodVersion = "recorded-speed-provider-mode-hypotheses-v3"
    public let method: String
    public let requiresHumanReview: Bool
    public let stages: [RecallRouteModeSuggestion]
    public let warnings: [String]

    public static func make(input: RecallRouteStageInput, intervals: [SemanticInterval], intervalReviews: [TripReviewRevision] = []) throws -> Self {
        guard intervals.count <= 10_000, intervalReviews.count <= 10_000, intervals.allSatisfy({
            $0.start.timeIntervalSince1970.isFinite && $0.end.timeIntervalSince1970.isFinite && $0.end >= $0.start
        }) else { throw LibraryError.temporal(String(localized: "이동 해석의 시간·분량을 확인하세요. 한 번에10,000개 이하의 해석을 비교합니다.")) }
        let activities = intervals.filter { $0.kind == .activity }
        let reviews = Dictionary(intervalReviews.map { ($0.candidateID, $0) }, uniquingKeysWith: { _, newer in newer })
        func effectiveMode(_ interval: SemanticInterval) -> TravelMode? {
            if let review = reviews[interval.id] {
                if review.decision == .dismissed { return nil }
                if review.decision == .accepted { return review.mode == .unknown ? nil : review.mode }
            }
            return providerMode(interval.providerType)
        }
        var stages: [RecallRouteModeSuggestion] = []
        for index in input.points.indices.dropLast() {
            try Task.checkCancellation()
            let before = input.points[index], after = input.points[index + 1]
            let duration = after.timestamp.timeIntervalSince(before.timestamp)
            // Missing accuracy is an explicit assumed margin, not measured precision.
            let margin = (before.accuracyMeters ?? 25) + (after.accuracyMeters ?? 25)
            let speed = max(0, GeoMath.distance(before.coordinate, after.coordinate) - margin) / duration
            let overlap = activities.filter { $0.start < after.timestamp && $0.end > before.timestamp }
            guard overlap.count <= 32 else { throw LibraryError.temporal(String(localized: "한 구간에 이동 해석이32개 넘게 겹칩니다. 자료의 중복·시간대를 먼저 검토해주세요.")) }
            let full = overlap.filter { $0.start <= before.timestamp && $0.end >= after.timestamp }
            let providerModes = Set(overlap.compactMap { providerMode($0.providerType) })
            let interpretedModes = Set(overlap.compactMap(effectiveMode))
            let coveringModes = Set(full.compactMap(effectiveMode))
            let rejected = overlap.contains { interval in
                guard let review = reviews[interval.id] else { return false }
                return review.decision == .dismissed || (review.decision == .accepted && review.mode == .unknown)
            }
            let reviewed = overlap.contains { reviews[$0.id]?.decision == .accepted }
            let speedModes: [TravelMode]
            if speed < RoadPaceEvidence.walkingReviewSpeed { speedModes = [.unknown, .walking, .cycling, .road] }
            else if speed < 12 { speedModes = [.unknown, .cycling, .road, .rail] }
            else if speed < 85 { speedModes = [.unknown, .road, .rail] }
            else { speedModes = [.unknown, .flight] }
            let mode: TravelMode, kind: RecallRouteModeEvidence.Kind, reason: String
            if duration > 600 {
                mode = .unknown; kind = .conflictOrGap
                reason = "위치 기록 사이가10분 넘게 비어 있습니다. 이 안의 수단 전환은 미확인입니다."
            } else if !overlap.isEmpty {
                if !rejected, coveringModes.count == 1, interpretedModes == coveringModes,
                   full.count == overlap.count, let proposed = coveringModes.first,
                   !overlap.contains(where: { effectiveMode($0) == nil }),
                   !(proposed == .walking && speed > 3), !(proposed == .cycling && speed > 15) {
                    mode = proposed; kind = reviewed ? .reviewedInterpretation : .providerInterpretation
                    if !reviewed, proposed == .road, full.contains(where: { $0.providerType?.uppercased() == "IN_BUS" }) {
                        reason = "Timeline의 버스 이동 기록에 따라 도로 이동을 제안합니다. 실제 버스 노선·정류장·탑승 여부는 미확인입니다."
                    } else {
                        reason = reviewed ? "사용자가 검토·수정한 Timeline 수단을 참고한 가설입니다. 원래 제공자 해석과 사용자 검토를 함께 보존합니다." : "이 시간을 덮는 Timeline 이동 해석을 참고한 가설입니다. 실제 탑승이나 정확도 점수가 아닙니다."
                    }
                } else {
                    mode = .unknown; kind = .conflictOrGap
                    reason = rejected ? "사용자가 거부했거나 수단 미확인으로 검토한 Timeline 해석이 있습니다. 거부한 해석으로 수단을 채우지 않습니다." : "Timeline 해석이 서로 다르거나 위치 기록 사이에서 바뀌거나 속도와 맞지 않습니다. 전환 구간은 미확인입니다."
                }
            } else if speed <= 0 || speed >= 85 {
                mode = .unknown; kind = .speedHypothesis
                reason = "기록의 오차·속도만으로 수단을 고를 수 없습니다. 가능한 대안을 비교해주세요."
            } else {
                mode = speed < RoadPaceEvidence.walkingReviewSpeed ? .walking : .road; kind = .speedHypothesis
                reason = "위치·시각으로 계산한 최소 평균 속도에 따른 후보입니다. 정차한 차량·자전거·열차 등 다른 수단도 가능하며 검토가 필요합니다."
            }
            let alternatives = TravelMode.allCases.filter { speedModes.contains($0) || providerModes.contains($0) || interpretedModes.contains($0) || $0 == mode || $0 == .unknown }
            let evidence = RecallRouteModeEvidence(kind: kind, observationIDs: [before.id, after.id],
                intervalIDs: overlap.map(\.id).sorted { $0.uuidString < $1.uuidString },
                reviewIDs: overlap.compactMap { reviews[$0.id]?.id }.sorted { $0.uuidString < $1.uuidString }, lowerBoundMetersPerSecond: speed,
                reason: reason + (before.accuracyMeters == nil || after.accuracyMeters == nil ? " 정확도가 없는 기록에는25m의 가정 오차를 사용했습니다." : ""))
            if let previous = stages.last, previous.mode == mode {
                stages[stages.count - 1] = .init(id: previous.id, mode: mode,
                    alternatives: TravelMode.allCases.filter { previous.alternatives.contains($0) || alternatives.contains($0) },
                    observationIDs: previous.observationIDs + [after.id], evidence: previous.evidence + [evidence], transitionWindow: previous.transitionWindow)
            } else {
                let window = index > 0 ? DateInterval(start: input.points[index - 1].timestamp, end: after.timestamp) : nil
                stages.append(.init(id: before.id, mode: mode, alternatives: alternatives, observationIDs: [before.id, after.id], evidence: [evidence], transitionWindow: window))
            }
            guard stages.count <= 16 else { throw LibraryError.temporal(String(localized: "수단 후보가 자주 바뀌어16단계를 넘었습니다. 원래 기록을 검토하고 수동으로 전환을 정해주세요.")) }
        }
        return Self(method: methodVersion, requiresHumanReview: true, stages: stages,
            warnings: ["수단 제안은 관측된 탑승 기록이 아닙니다. 도로 연결 성공이나 속도만으로 실제 수단·우버 이용을 확정하지 않습니다.",
                       "전환 범위는 앞뒤 위치 기록으로 둘러싼 검토 범위이며, 하차 위치·시각을 새로 만들지 않습니다."])
    }

    private static func providerMode(_ raw: String?) -> TravelMode? {
        switch raw?.uppercased() {
        case "WALKING", "RUNNING": .walking
        case "CYCLING", "ON_BICYCLE": .cycling
        case "IN_PASSENGER_VEHICLE", "IN_VEHICLE", "IN_BUS": .road
        case "IN_TRAIN", "IN_SUBWAY", "IN_TRAM": .rail
        case "FLYING", "IN_FLIGHT": .flight
        case "IN_FERRY", "IN_BOAT": .ferry
        default: nil
        }
    }
}
