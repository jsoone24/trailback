import Foundation

/// One adjacent path-option pair. A shared recorded waypoint does not establish a
/// physical connection between independently snapped vehicle/pedestrian networks.
public struct RecallRouteStageTransfer: Identifiable, Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case sharedNetworkPosition, coincidentUnverified, unknownGap, unavailable
    }
    public var id: String {
        "\(fromStageID):\(toStageID):\(fromPathID?.uuidString ?? "unknown"):\(toPathID?.uuidString ?? "unknown")"
    }
    public let fromStageID: UUID
    public let toStageID: UUID
    public let boundaryObservationID: UUID
    public let fromPathID: UUID?
    public let toPathID: UUID?
    public let fromCoordinate: GeoCoordinate?
    public let toCoordinate: GeoCoordinate?
    public let fromSnapDistanceMeters: Double?
    public let toSnapDistanceMeters: Double?
    public let distanceMeters: Double?
    public let state: State
    public let reason: String

    static func options(stages: [RecallRouteStagePreviewItem], graph: RoadNetwork?, selectedPathIDs: [UUID: UUID]? = nil) throws -> [Self] {
        var result: [Self] = []
        for index in stages.indices.dropLast() {
            let before = stages[index], after = stages[index + 1]
            guard let boundary = before.stage.observationIDs.last, boundary == after.stage.observationIDs.first else {
                throw LibraryError.temporal(String(localized: "앞뒤 이동 단계의 전환 기록이 일치하지 않습니다."))
            }
            let fromOptions = feasibleOptions(before, selected: selectedPathIDs), toOptions = feasibleOptions(after, selected: selectedPathIDs)
            for from in fromOptions {
                for to in toOptions {
                    try Task.checkCancellation()
                    let start = from?.geometry.last, end = to?.geometry.first
                    let fromSnap = from?.snaps.last, toSnap = to?.snaps.first
                    let distance: Double?
                    let state: State
                    let reason: String
                    if let start, let end, let fromSnap, let toSnap,
                       GeoMath.distance(start, fromSnap.coordinate) < 0.01,
                       GeoMath.distance(end, toSnap.coordinate) < 0.01 {
                        let separation = GeoMath.distance(start, end)
                        distance = separation
                        // Virtual IDs are allocated independently for each attachment. Equal
                        // IDs only prove a shared node when it belongs to the original graph.
                        let sameDataset = before.sourceDataset?.id == after.sourceDataset?.id && (before.sourceDataset != nil || graph != nil)
                        let originalNodeProven = graph?.nodes[fromSnap.nodeID] != nil ||
                            (before.originalSnapNodeIDs.contains(fromSnap.nodeID) && after.originalSnapNodeIDs.contains(toSnap.nodeID))
                        let sameOriginalNode = sameDataset && fromSnap.nodeID == toSnap.nodeID && originalNodeProven
                        let sameEdgePosition = sameDataset && fromSnap.wayID == toSnap.wayID && fromSnap.edgeIndex == toSnap.edgeIndex &&
                            abs(fromSnap.fraction - toSnap.fraction) < 1e-9
                        if separation > 0.01 {
                            state = .unknownGap
                            reason = "차량·보행 등 앞뒤 경로 끝점이 약\(Int(ceil(separation)))m 떨어져 있습니다. 전환 사이의 길은 미확인입니다."
                        } else if sameOriginalNode || sameEdgePosition {
                            state = .sharedNetworkPosition
                            reason = "계산한 경로가 같은 도로망 위치에서 만납니다. 실제 하차·탑승은 별도 근거가 필요한 가설입니다."
                        } else {
                            state = .coincidentUnverified
                            reason = "끝점 위치는 같지만 도로망의 실제 전환 연결은 미확인입니다. 겹치는 다리·층간 이동 등을 확인하세요."
                        }
                    } else if let start, let end {
                        distance = GeoMath.distance(start, end); state = .unknownGap
                        reason = "공항·역·부두에서 앞뒤 수단을 연결한 실제 접근·승하차 경로는 미확인입니다. 임의의 연결선은 만들지 않습니다."
                    } else {
                        distance = nil; state = .unavailable
                        reason = "앞뒤 단계의 경로 또는 연결 위치가 부족해 전환 구간은 미확인입니다."
                    }
                    result.append(Self(fromStageID: before.id, toStageID: after.id, boundaryObservationID: boundary,
                        fromPathID: from?.id, toPathID: to?.id, fromCoordinate: start, toCoordinate: end,
                        fromSnapDistanceMeters: fromSnap?.distanceMeters, toSnapDistanceMeters: toSnap?.distanceMeters,
                        distanceMeters: distance, state: state, reason: reason))
                }
            }
        }
        return result
    }

    private struct EndpointPath {
        let id: UUID
        let geometry: [GeoCoordinate]
        let snaps: [NetworkSnap]
    }
    private static func feasibleOptions(_ stage: RecallRouteStagePreviewItem, selected: [UUID: UUID]?) -> [EndpointPath?] {
        let roads = (stage.proposal?.options ?? []).filter { $0.path.feasibleUnderProfile == true }
            .map { EndpointPath(id: $0.id, geometry: $0.path.geometry, snaps: $0.snaps) }
        let transport = stage.transportPaths.filter(\.feasibleUnderProfile).map { EndpointPath(id: $0.id, geometry: $0.geometry, snaps: $0.snaps) }
        let flights = stage.flightOptions.filter { $0.proposal.fitsEvidenceBounds }.map { option in
            let first = option.proposal.geometry.segments.first?.geometry.first
            let last = option.proposal.geometry.segments.last?.geometry.last
            return EndpointPath(id: option.id, geometry: [first, last].compactMap { $0 }, snaps: [])
        }
        let transit = stage.transitOptions.map { option in
            let first = option.option.legs.first?.geometry?.first, last = option.option.legs.last?.geometry?.last
            return EndpointPath(id: option.id, geometry: [first, last].compactMap { $0 }, snaps: [])
        }
        let options = roads + transport + flights + transit
        if let selected { return [options.first { $0.id == selected[stage.id] }] }
        return options.isEmpty ? [nil] : options.map(Optional.some)
    }
}
