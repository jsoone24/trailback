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
    /// The roads, decoded when first asked: a row read from the library keeps its bytes until a road is drawn or compared (`LazyRoadOptions`).
    private let lazyOptions: LazyRoadOptions
    public var options: [RoadRouteOption] { lazyOptions.options }
    /// `options.contains { $0.path.feasibleUnderProfile == true }`, read from the stored row without decoding the roads where it can be.
    var hasFeasibleOption: Bool { lazyOptions.hasFeasibleOption }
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

    init(id: UUID, tripID: UUID, analysisID: UUID, analysisSignature: String, movementID: UUID, datasetID: UUID, datasetDigest: String,
         mode: RoadMode, maximumSnapDistance: Double, requestSignature: String, points: [TrackObservation], isPartial: Bool,
         options: [RoadRouteOption], unknownReason: String?, createdAt: Date,
         supportingTrackPoints: [TrackObservation]? = nil, walkingSearchRetryOf: UUID? = nil, carriedFromProposalID: UUID? = nil,
         drivingTimingVersion: String? = nil, routeStart: Date? = nil, networkDiscontinuity: Bool? = nil,
         positionAdjustments: [RoadPositionAdjustment]? = nil, nodeRulesVersion: String? = nil, openedEndWayIDs: [Int64]? = nil,
         otherAreas: [Area]? = nil, joinedAreasVersion: String? = nil, ownerRequestDigest: String? = nil, ownerGroundUnread: Bool? = nil,
         widenedGroundBuild: String? = nil, accessLegsVersion: String? = nil) {
        self.id = id; self.tripID = tripID; self.analysisID = analysisID; self.analysisSignature = analysisSignature
        self.movementID = movementID; self.datasetID = datasetID; self.datasetDigest = datasetDigest; self.mode = mode
        self.maximumSnapDistance = maximumSnapDistance; self.requestSignature = requestSignature; self.points = points
        self.isPartial = isPartial; lazyOptions = LazyRoadOptions(value: options); self.unknownReason = unknownReason
        self.createdAt = createdAt; self.supportingTrackPoints = supportingTrackPoints; self.walkingSearchRetryOf = walkingSearchRetryOf
        self.carriedFromProposalID = carriedFromProposalID; self.drivingTimingVersion = drivingTimingVersion; self.routeStart = routeStart
        self.networkDiscontinuity = networkDiscontinuity; self.positionAdjustments = positionAdjustments
        self.nodeRulesVersion = nodeRulesVersion; self.openedEndWayIDs = openedEndWayIDs; self.otherAreas = otherAreas
        self.joinedAreasVersion = joinedAreasVersion; self.ownerRequestDigest = ownerRequestDigest
        self.ownerGroundUnread = ownerGroundUnread; self.widenedGroundBuild = widenedGroundBuild; self.accessLegsVersion = accessLegsVersion
    }
    private enum CodingKeys: String, CodingKey { case id, tripID, analysisID, analysisSignature, movementID, datasetID, datasetDigest, mode, maximumSnapDistance, requestSignature, points, isPartial, lazyOptions = "options", unknownReason, createdAt, supportingTrackPoints, walkingSearchRetryOf, carriedFromProposalID, drivingTimingVersion, routeStart, networkDiscontinuity, positionAdjustments, nodeRulesVersion, openedEndWayIDs, otherAreas, joinedAreasVersion, ownerRequestDigest, ownerGroundUnread, widenedGroundBuild, accessLegsVersion }

    /// For `FastRoadRows`: the fields at once, the roads left as the stored row's bytes.
    init(id: UUID, tripID: UUID, analysisID: UUID, analysisSignature: String, movementID: UUID, datasetID: UUID, datasetDigest: String,
         mode: RoadMode, maximumSnapDistance: Double, requestSignature: String, points: [TrackObservation], isPartial: Bool,
         lazyOptions: LazyRoadOptions, unknownReason: String?, createdAt: Date) {
        self.id = id; self.tripID = tripID; self.analysisID = analysisID; self.analysisSignature = analysisSignature
        self.movementID = movementID; self.datasetID = datasetID; self.datasetDigest = datasetDigest; self.mode = mode
        self.maximumSnapDistance = maximumSnapDistance; self.requestSignature = requestSignature; self.points = points
        self.isPartial = isPartial; self.lazyOptions = lazyOptions; self.unknownReason = unknownReason; self.createdAt = createdAt
    }
    /// As the synthesized decoder reads every field, except that `points` of a stored row is read straight from its bytes
    /// (`FastJSONReader`); a row it does not recognise is decoded as before.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); tripID = try c.decode(UUID.self, forKey: .tripID)
        analysisID = try c.decode(UUID.self, forKey: .analysisID); analysisSignature = try c.decode(String.self, forKey: .analysisSignature)
        movementID = try c.decode(UUID.self, forKey: .movementID); datasetID = try c.decode(UUID.self, forKey: .datasetID)
        datasetDigest = try c.decode(String.self, forKey: .datasetDigest); mode = try c.decode(RoadMode.self, forKey: .mode)
        maximumSnapDistance = try c.decode(Double.self, forKey: .maximumSnapDistance)
        requestSignature = try c.decode(String.self, forKey: .requestSignature)
        if Database.fastRowsEnabled, let row = decoder.userInfo[.proposalRow] as? Data, let fast = FastJSONReader.observations(forKey: "points", in: row) {
            points = fast
        } else {
            points = try c.decode([TrackObservation].self, forKey: .points)
        }
        isPartial = try c.decode(Bool.self, forKey: .isPartial); lazyOptions = try c.decode(LazyRoadOptions.self, forKey: .lazyOptions)
        unknownReason = try c.decodeIfPresent(String.self, forKey: .unknownReason); createdAt = try c.decode(Date.self, forKey: .createdAt)
        if let row = decoder.userInfo[.proposalRow] as? Data, c.contains(.supportingTrackPoints), try !c.decodeNil(forKey: .supportingTrackPoints),
           let fast = FastJSONReader.observations(forKey: "supportingTrackPoints", in: row) {
            supportingTrackPoints = fast
        } else {
            supportingTrackPoints = try c.decodeIfPresent([TrackObservation].self, forKey: .supportingTrackPoints)
        }
        walkingSearchRetryOf = try c.decodeIfPresent(UUID.self, forKey: .walkingSearchRetryOf)
        carriedFromProposalID = try c.decodeIfPresent(UUID.self, forKey: .carriedFromProposalID)
        drivingTimingVersion = try c.decodeIfPresent(String.self, forKey: .drivingTimingVersion)
        routeStart = try c.decodeIfPresent(Date.self, forKey: .routeStart)
        networkDiscontinuity = try c.decodeIfPresent(Bool.self, forKey: .networkDiscontinuity)
        positionAdjustments = try c.decodeIfPresent([RoadPositionAdjustment].self, forKey: .positionAdjustments)
        nodeRulesVersion = try c.decodeIfPresent(String.self, forKey: .nodeRulesVersion)
        openedEndWayIDs = try c.decodeIfPresent([Int64].self, forKey: .openedEndWayIDs)
        otherAreas = try c.decodeIfPresent([Area].self, forKey: .otherAreas)
        joinedAreasVersion = try c.decodeIfPresent(String.self, forKey: .joinedAreasVersion)
        ownerRequestDigest = try c.decodeIfPresent(String.self, forKey: .ownerRequestDigest)
        ownerGroundUnread = try c.decodeIfPresent(Bool.self, forKey: .ownerGroundUnread)
        widenedGroundBuild = try c.decodeIfPresent(String.self, forKey: .widenedGroundBuild)
        accessLegsVersion = try c.decodeIfPresent(String.self, forKey: .accessLegsVersion)
    }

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

extension CodingUserInfoKey {
    /// The stored bytes of the proposal row being decoded (`Database.decodeAll` sets it for proposals), so the roads can be decoded later.
    static let proposalRow = CodingUserInfoKey(rawValue: "trailback.proposalRow")!
}

/// The roads of a proposal. A proposal read from a stored row holds the row until they are first asked, then decodes them once from
/// it; every other decoder (no row in its `userInfo`) and every proposal made in the app has them at once. The values are the same
/// either way, and two proposals are equal when their roads are.
final class LazyRoadOptions: Codable, Equatable, @unchecked Sendable {
    /// How many proposals have had their roads decoded from a row since the process began (for the trip.open trace).
    static var decodedFromRows: Int { counter.lock.lock(); defer { counter.lock.unlock() }; return counter.value }
    private final class Counter: @unchecked Sendable { let lock = NSLock(); var value = 0 }
    private static let counter = Counter()
    private let lock = NSLock()
    private var row: Data?
    private var value: [RoadRouteOption]?
    init(value: [RoadRouteOption]) { self.value = value }
    /// Whether some road is feasible under its profile. Answered from the row's bytes when every `feasibleUnderProfile` in it
    /// is a plain true, false or null (the key appears in a road's path and nowhere else); any other shape decodes the roads.
    var hasFeasibleOption: Bool {
        lock.lock()
        let held = value, bytes = row
        lock.unlock()
        if let held { return held.contains { $0.path.feasibleUnderProfile == true } }
        if let bytes, let answer = Self.feasibleInRow(bytes) { return answer }
        return options.contains { $0.path.feasibleUnderProfile == true }
    }
    private static func feasibleInRow(_ row: Data) -> Bool? {
        let key = Array("\"feasibleUnderProfile\":".utf8), yes = Array("true".utf8), no = Array("false".utf8), null = Array("null".utf8)
        return row.withUnsafeBytes { raw -> Bool? in
            let bytes = raw.bindMemory(to: UInt8.self)
            var found = false, i = 0
            let end = bytes.count - key.count
            while i <= end {
                if bytes[i] == key[0], bytes[i + 1] == key[1] {
                    var same = true
                    for k in 2..<key.count where bytes[i + k] != key[k] { same = false; break }
                    if same {
                        let at = i + key.count
                        func starts(_ word: [UInt8]) -> Bool { at + word.count <= bytes.count && (0..<word.count).allSatisfy { bytes[at + $0] == word[$0] } }
                        if starts(yes) { return true }
                        guard starts(no) || starts(null) else { return nil }
                        found = true
                        i = at
                        continue
                    }
                }
                i += 1
            }
            return found ? false : nil
        }
    }
    /// The roads left in their stored row, decoded when first asked (`FastRoadRows`).
    init(row: Data) { self.row = row }
    required init(from decoder: Decoder) throws {
        if let row = decoder.userInfo[.proposalRow] as? Data { self.row = row }
        else { value = try [RoadRouteOption](from: decoder) }
    }
    func encode(to encoder: Encoder) throws { try options.encode(to: encoder) }
    var options: [RoadRouteOption] {
        lock.lock(); defer { lock.unlock() }
        if let value { return value }
        struct OnlyOptions: Decodable { let options: [RoadRouteOption] }
        let decoded = row.flatMap { FastRoadRows.options(in: $0) }
            ?? (try? JSONDecoder().decode(OnlyOptions.self, from: row ?? Data()).options) ?? []
        value = decoded; row = nil
        Self.counter.lock.lock(); Self.counter.value += 1; Self.counter.lock.unlock()
        return decoded
    }
    static func == (lhs: LazyRoadOptions, rhs: LazyRoadOptions) -> Bool { lhs === rhs || lhs.options == rhs.options }
}

/// For the trip.open trace: how many proposals have had their roads decoded from a stored row so far.
public enum RoadRouteProposalTrace {
    public static var roadsRead: Int { LazyRoadOptions.decodedFromRows }
}
