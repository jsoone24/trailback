import Foundation

public struct TransitRouteOption: Identifiable, Codable, Sendable {
    public let id: UUID
    public let legs: [GTFSScheduledLeg]
    public let transferMinimumSeconds: Int?
    public let startDistanceMeters: Double?
    public let endDistanceMeters: Double?
    public let startTimeErrorSeconds: Double
    public let endTimeErrorSeconds: Double
    public let fitsEndpointConstraints: Bool
    public let assumptions: [String]

    // Keep the published legs intact; missing access and transfers are
    // diagnostics, never extra geometry. One metre allows rounding only.
    public enum UnrepresentedConnection: String, CaseIterable, Sendable { case approach, transfer, egress }
    func unrepresentedConnections(observations: [TrackObservation]) -> [UnrepresentedConnection] {
        var gaps: [UnrepresentedConnection] = []
        if let origin = observations.first?.coordinate, let boarding = legs.first?.geometry?.first,
           GeoMath.distance(origin, boarding) > 1 { gaps.append(.approach) }
        for (previous, next) in zip(legs, legs.dropFirst()) {
            if let arrival = previous.geometry?.last, let departure = next.geometry?.first,
               GeoMath.distance(arrival, departure) > 1 { gaps.append(.transfer) }
        }
        if let arrival = legs.last?.geometry?.last, let destination = observations.last?.coordinate,
           GeoMath.distance(arrival, destination) > 1 { gaps.append(.egress) }
        return gaps
    }
}
public struct TransitRouteProposal: Identifiable, Codable, Sendable {
    public let id: UUID
    public let tripID: UUID
    public let analysisID: UUID
    public let analysisSignature: String
    public let datasetID: UUID
    public let datasetDigest: String
    public let serviceDay: String
    public let fromStopID: String
    public let viaStopID: String?
    public let toStopID: String
    public let maximumStopDistance: Double
    public let timeTolerance: Double
    public let observations: [TrackObservation]
    public let isPartial: Bool
    public let options: [TransitRouteOption]
    public var photoWindowMovementID: UUID? = nil
    public var stationAnchors: RailWindowAnchors? = nil
    public var railAccessRoads: [RailAccessRoad]? = nil
    public let unknownReason: String?
    public let requestSignature: String
    public let createdAt: Date
}
extension TransitRouteProposal {
    func unknownConnections(for option: TransitRouteOption) -> [TransitRouteOption.UnrepresentedConnection] {
        var gaps = option.unrepresentedConnections(observations: observations)
        if photoWindowMovementID != nil {
            if option.startTimeErrorSeconds > 0, !gaps.contains(.approach) { gaps.insert(.approach, at: 0) }
            if option.legs.count == 2, option.legs[0].arrival < option.legs[1].departure, !gaps.contains(.transfer) { gaps.append(.transfer) }
            if option.endTimeErrorSeconds > 0, !gaps.contains(.egress) { gaps.append(.egress) }
        }
        return gaps
    }
}
public struct TransitRouteReview: Identifiable, Codable, Sendable {
    public let id: UUID
    public let proposalID: UUID
    public let optionID: UUID?
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
}
public struct TransitRouteSnapshot: Sendable {
    public let datasets: [TransitDataset]
    public let proposals: [TransitRouteProposal]
    public let reviews: [TransitRouteReview]
    public func review(for proposalID: UUID) -> TransitRouteReview? { reviews.last { $0.proposalID == proposalID } }
}
