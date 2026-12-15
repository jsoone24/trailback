import Foundation
import CryptoKit

extension LibrarySession {
    public func plannedRoutingSnapshot() throws -> PlannedRoutingSnapshot {
        PlannedRoutingSnapshot(proposals: try database.entities("plannedRouteProposal", as: PlannedRouteProposal.self),
            reviews: try database.entities("plannedRouteReview", as: PlannedRouteReview.self))
    }

    @discardableResult public func proposePlannedRoute(tripID: UUID, fromItemID: UUID, toItemID: UUID,
        datasetID: UUID, mode: RoadMode, timeAssumptions: PlannedRouteTimeAssumptions, maximumSnapDistance: Double = 100) throws -> PlannedRouteProposal {
        try Task.checkCancellation()
        try timeAssumptions.validate(for: mode)
        guard maximumSnapDistance.isFinite, (0...1000).contains(maximumSnapDistance), fromItemID != toItemID else {
            throw ItineraryError.invalid(String(localized: "서로 다른 출발·도착 일정과 0에서 1,000m 사이의 범위를 선택하세요."))
        }
        let workspace = try readItineraryWorkspace(tripID)
        guard !workspace.isTripStale, let plan = workspace.revision,
              let first = plan.items.first(where: { $0.id == fromItemID }), let last = plan.items.first(where: { $0.id == toItemID }),
              first.draft.day == last.draft.day else {
            throw ItineraryError.invalid(String(localized: "현재 저장된 계획의 같은 날에서 출발·도착 일정을 선택하세요. 여행이 바뀌었다면 계획을 먼저 확인하세요."))
        }
        let from = try plannedEndpoint(first), to = try plannedEndpoint(last)
        guard let dataset = try routingSnapshot().datasets.first(where: { $0.id == datasetID }) else {
            throw ItineraryError.invalid(String(localized: "이 보관함에 가져온 도로망을 선택하세요."))
        }
        // This verifies retained bytes even when the graph is cached or the request is reused.
        let graph = try network(datasetID: datasetID)
        struct Request: Encodable {
            let method = PlannedRouteProposal.methodVersion
            let routingVersion = "spherical-edge-layered-network-v2"
            let itineraryRevisionID: UUID
            let datasetID: UUID
            let datasetDigest: String
            let from: UUID
            let to: UUID
            let mode: RoadMode
            let timeAssumptions: PlannedRouteTimeAssumptions
            let maximumSnapDistance: Double
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let request = Request(itineraryRevisionID: plan.id, datasetID: dataset.id, datasetDigest: dataset.contentDigest,
            from: fromItemID, to: toItemID, mode: mode, timeAssumptions: timeAssumptions, maximumSnapDistance: maximumSnapDistance)
        let signature = SHA256.hash(data: try encoder.encode(request)).map { String(format: "%02x", $0) }.joined()
        if let reused = try plannedRoutingSnapshot().proposals.last(where: { $0.requestSignature == signature }) {
            return try plannedRouteTransaction { try validatePlannedRouteSource(reused); return reused }
        }
        let attachment = try NetworkSnapper.attach([from.coordinate, to.coordinate], to: graph, mode: mode, maximumDistance: maximumSnapDistance)
        let choices = attachment.snaps.map { group in Dictionary(group.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min) }
        let paths = try RoadRouter.matchedCandidates(in: attachment.network, waypointChoices: choices, mode: mode)
            .filter { $0.geometry.count >= 2 && $0.distanceMeters > 0 }
        let timings = try RoadRouter.timingSegments(in: attachment.network, paths: paths,
            minimumMetersPerSecond: timeAssumptions.minimumMetersPerSecond, maximumMetersPerSecond: timeAssumptions.maximumMetersPerSecond)
        let options = try paths.map { path in
            let snaps = zip(attachment.snaps, path.waypointNodeIDs).compactMap { group, id in group.first { $0.nodeID == id } }
            guard let segments = timings[path.id] else { throw ItineraryError.invalid(String(localized: "이 경로의 구간 이동시간을 확인할 수 없습니다.")) }
            return PlannedRouteOption(path: path, snaps: snaps, timingSegments: segments, duration: try timeAssumptions.duration(for: segments, mode: mode))
        }
        let proposal = PlannedRouteProposal(id: UUID(), tripID: tripID, tripRevisionID: plan.tripRevisionID, itineraryRevisionID: plan.id,
            from: from, to: to, dataset: dataset, mode: mode, timeAssumptions: timeAssumptions, maximumSnapDistance: maximumSnapDistance,
            requestSignature: signature, method: PlannedRouteProposal.methodVersion, options: options,
            unknownReason: options.isEmpty ? "선택한 도로망과 이동 방식으로 두 예정지를 연결할 경로를 찾지 못했습니다. 실제 이동이나 직선 경로를 만들지 않습니다." : nil,
            createdAt: Date())
        try Task.checkCancellation()
        return try plannedRouteTransaction {
            try Task.checkCancellation()
            try validatePlannedRouteSource(proposal)
            // A different LibrarySession may have committed the same request during computation.
            if let reused = try plannedRoutingSnapshot().proposals.last(where: { $0.requestSignature == signature }) { return reused }
            try database.insert(proposal, id: proposal.id, kind: "plannedRouteProposal")
            return proposal
        }
    }

    @discardableResult public func reviewPlannedRoute(proposalID: UUID, pathID: UUID?, expectedReviewID: UUID?, reason: String) throws -> PlannedRouteReview {
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reason.count <= 4000 else {
            throw ItineraryError.invalid(String(localized: "계획 경로를 고르거나 미확인으로 남기는 근거를 4,000자 이내로 적어주세요."))
        }
        return try plannedRouteTransaction {
            let snapshot = try plannedRoutingSnapshot()
            guard let proposal = snapshot.proposals.first(where: { $0.id == proposalID }),
                  pathID == nil || proposal.options.contains(where: { $0.id == pathID }) else {
                throw ItineraryError.invalid(String(localized: "이 계획 경로의 대안을 선택하거나 미확인으로 남겨주세요."))
            }
            let latest = snapshot.selection(itineraryRevisionID: proposal.itineraryRevisionID, fromItemID: proposal.fromItemID, toItemID: proposal.toItemID)
            guard latest?.review.id == expectedReviewID else { throw ItineraryError.changed }
            try validatePlannedRouteSource(proposal)
            let review = PlannedRouteReview(id: UUID(), proposalID: proposalID, pathID: pathID, reason: reason, createdAt: Date(), supersedesID: expectedReviewID)
            try database.insert(review, id: review.id, kind: "plannedRouteReview")
            return review
        }
    }

    private func plannedEndpoint(_ item: ItineraryItem) throws -> PlannedRouteEndpoint {
        guard let coordinate = item.draft.coordinate else { throw ItineraryError.invalid(String(localized: "출발·도착 일정에 계획한 장소의 위치를 먼저 정해주세요.")) }
        _ = try GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return PlannedRouteEndpoint(itemID: item.id, title: item.draft.title, day: item.draft.day, coordinate: coordinate,
            plannedStart: item.draft.start, plannedEnd: item.draft.end)
    }

    private func validatePlannedRouteSource(_ proposal: PlannedRouteProposal) throws {
        let workspace = try readItineraryWorkspace(proposal.tripID)
        guard !workspace.isTripStale, workspace.revision?.id == proposal.itineraryRevisionID,
              workspace.tripRevision.id == proposal.tripRevisionID, proposal.method == PlannedRouteProposal.methodVersion else { throw ItineraryError.changed }
        try proposal.timeAssumptions.validate(for: proposal.mode)
        _ = try rawNetwork(datasetID: proposal.datasetID)
        guard try routingSnapshot().datasets.first(where: { $0.id == proposal.datasetID })?.contentDigest == proposal.datasetDigest else {
            throw ItineraryError.invalid(String(localized: "보관된 도로망 근거가 달라졌습니다. 계획 경로를 다시 계산하세요."))
        }
    }

    private func plannedRouteTransaction<T>(_ action: () throws -> T) throws -> T {
        try database.execute("BEGIN IMMEDIATE")
        do { let result = try action(); try database.execute("COMMIT"); return result }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
}
