import Foundation

/// A frozen reviewed hypothesis. A sampled segment never confirms flight identity or travel.
public struct JournalRoutePart: Codable, Equatable, Sendable {
    public let mode: String
    public let geometry: [GeoCoordinate]?
    public let state: TravelEvidenceState
    public let notes: [String]
    /// Known temporal boundaries do not imply any geometry or travel mode.
    public var interval: DateInterval? = nil
    public var taxiReference: RecallManualRoutePart.TaxiReference? = nil
    public var railAccess: RailAccessPartCredit? = nil
}

public struct RailAccessPartCredit: Codable, Equatable, Sendable {
    public let title, attribution: String
    public let licenseURL: String?
    public let observationIDs: [UUID]
}

public struct JournalRouteSource: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case road, transit, flight, transportNetwork, pinnedConstraint }
    public var id: UUID { reviewID }
    public let kind: Kind
    public let proposalID: UUID
    public let reviewID: UUID
    public let analysisID: UUID
    public let title: String
    public let start: Date
    public let end: Date
    public let parts: [JournalRoutePart]
    public let sourceDigests: [String: String]
    public let observationIDs: [UUID]
    public let attribution: String
    public let licenseURL: String?
    public let reason: String
    public let notes: [String]
    public var ferryPhotoWindow: FerryPhotoWindow? = nil
    public var ferryAnchorReviewID: UUID? = nil
    public var photoRailMovementID: UUID? = nil
    public var mapPlaces: [PhotoMapPlaceReference]? = nil
    /// Frozen evidence receipt, separate from the selected geometry and journal cell link.
    public var excursionEvidenceRevisionID: UUID? = nil
    /// The chain of a route the owner drew on the map (`RecallOwnerRoute.routeID`).
    public var ownerRouteID: UUID? = nil
    /// Always inferred, independently of whether some coordinates are observed samples.
    public var associationState: TravelEvidenceState { .inferred }

    /// A drawing may contain separated lines; a missing connector has no timestamp of its own.
    var unconnectedPinnedBoundaryCount: Int {
        guard kind == .pinnedConstraint else { return 0 }
        return zip(parts, parts.dropFirst()).reduce(into: 0) { count, pair in
            let (first, second) = pair
            guard first.state != .unknown, second.state != .unknown,
                  let a = first.geometry, a.count >= 2, let end = a.last,
                  let b = second.geometry, b.count >= 2, let start = b.first else { return }
            if GeoMath.distance(end, start) > 1 { count += 1 }
        }
    }
}
