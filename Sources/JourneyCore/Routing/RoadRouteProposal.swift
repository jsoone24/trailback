import Foundation

public struct RoadRouteOption: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID { path.id }
    public let path: NetworkPath
    public let snaps: [NetworkSnap]
    public var pedestrianMatch: PedestrianRoadMatch? = nil
    public var walkwayComparison: WalkwayComparison? = nil
    public var walkwayAnchorConflict: WalkwayAnchorConflict? = nil
}

public struct RoadRouteProposal: Identifiable, Codable, Equatable, Sendable {
    public internal(set) var id: UUID
    public let tripID: UUID
    public let analysisID: UUID
    public let analysisSignature: String
    public let movementID: UUID
    public let datasetID: UUID
    public let datasetDigest: String
    public let mode: RoadMode
    public let maximumSnapDistance: Double
    public let requestSignature: String
    public let points: [TrackObservation]
    public let isPartial: Bool
    public let options: [RoadRouteOption]
    public let unknownReason: String?
    public let createdAt: Date
    /// Raw track support, retained separately when exact-time photo anchors take precedence.
    public var supportingTrackPoints: [TrackObservation]? = nil
    /// Previous full walking attempt whose search stopped at the routing budget.
    public var walkingSearchRetryOf: UUID? = nil
    public var carriedFromProposalID: UUID? = nil
    /// Missing on proposals written by older versions. Keep them in history.
    public var drivingTimingVersion: String? = nil
    /// When the drawn road begins before the movement's first photo: a journey's slice that also holds
    /// the stretch travelled since the movement before it (no movement of the analysis holds it).
    public var routeStart: Date? = nil
    /// The graph cannot connect the ordered stops. Shorter consecutive spans
    /// can be tried without weakening a source-evidence or access decision.
    var networkDiscontinuity: Bool? = nil
    /// Positions this match moved onto a neighbouring road because the recorded ones could not be joined
    /// in the recorded time (`RoadSideCorrection`). Inferred: `points` keeps what was recorded.
    public var positionAdjustments: [RoadPositionAdjustment]? = nil
    /// The node access rules the match was made under (`NetworkAccess.nodeRulesVersion`); nil before they were recorded.
    var nodeRulesVersion: String? = nil
    /// Ways closed to the mode by a permit or private rule that this road was allowed on
    /// because they lie at an end of a move the owner gave the mode (`RoadNetwork.openingRestrictedAccess`):
    /// the map draws the road over them though they are closed elsewhere. Nil for every other road.
    var openedEndWayIDs: [Int64]? = nil
    /// The stored areas other than `datasetID` the line also comes from: a journey's slice matched over
    /// several areas joined, or a move whose parts were matched over different areas. Each must still be
    /// there with the same content for the line to be drawn, and its access rules hold for the line too.
    /// Nil for a line of one area, and on rows saved before it was recorded.
    public var otherAreas: [Area]? = nil
    /// The rules for which areas a long hop is matched over (`RecallRegionalRoadSources.joinedVersion`);
    /// nil on rows saved before they were recorded.
    var joinedAreasVersion: String? = nil
    /// What the request of a road matched under the owner's rules was signed with in place of
    /// `datasetDigest`: its areas joined, the owner's rules and each position's own snap radius
    /// (`RoadMatchRequest.ownerNote`, `snapLimits`); likewise for an automatic drive matched again over
    /// its wider ring. Nil for every other automatic road, and on owner's roads saved before it was recorded.
    var ownerRequestDigest: String? = nil
    /// On an owner's road that drew nothing: ring cells of the offline road store were left unread when it
    /// was looked for (past a run's cap, unreadable, or the search stopped), so the move is looked for
    /// again (`LibrarySession.movesMissingOwnerRoad`). Nil otherwise.
    var ownerGroundUnread: Bool? = nil
    /// On a drive of a move the owner gave no mode: the offline road store (its build) whose wider ring
    /// the road was looked for over once (`LibrarySession.proposeWiderGroundRoads`), so the move is not
    /// looked for again over the same store. Nil otherwise.
    var widenedGroundBuild: String? = nil
    /// On a road of a drive the owner chose: the rules for walks at its ends it was looked for under
    /// (`AccessLegs.version`). An owner's drive with no row under the current rules is looked for again
    /// (`LibrarySession.movesMissingOwnerRoad`). Nil otherwise.
    var accessLegsVersion: String? = nil

    public struct Area: Codable, Equatable, Sendable {
        public let id: UUID
        public let digest: String
    }
    /// No road was found under earlier node access rules, which closed passable barriers: look again.
    var mayJoinUnderCurrentNodeRules: Bool { options.isEmpty && nodeRulesVersion != NetworkAccess.nodeRulesVersion }
    public var hasCurrentTiming: Bool { mode != .driving || drivingTimingVersion == DrivingTimingProfile.version }
}

public struct RoadRouteReview: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let proposalID: UUID
    public let pathID: UUID?
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
    public var carriedFromReviewID: UUID? = nil
}

public struct RoutingSnapshot: Sendable {
    public let datasets: [NetworkDataset]
    public let proposals: [RoadRouteProposal]
    public let reviews: [RoadRouteReview]
    public func review(for proposalID: UUID) -> RoadRouteReview? { reviews.last { $0.proposalID == proposalID } }
}
