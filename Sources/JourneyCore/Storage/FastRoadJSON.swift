import Foundation

// A stored road proposal's roads (`options`) read by hand when plain. Anything in a road that is not plain (a walk's detail, a match
// record, an escaped text) and any element that fails is decoded by `JSONDecoder` from the bytes of that one value, so the result is
// what `JSONDecoder` gives for the row.

extension RowScanner {
    mutating func networkSnap() -> NetworkSnap? {
        var wayID: Int?, edgeIndex: Int?, fraction: Double?, coordinate: GeoCoordinate?, distance: Double?, nodeID: Int?
        guard object({ key, scanner in
            if key.isKey("wayID") { guard wayID == nil else { return false }; wayID = scanner.int(); return wayID != nil }
            if key.isKey("edgeIndex") { guard edgeIndex == nil else { return false }; edgeIndex = scanner.int(); return edgeIndex != nil }
            if key.isKey("fraction") { guard fraction == nil else { return false }; fraction = scanner.double(); return fraction != nil }
            if key.isKey("coordinate") { guard coordinate == nil else { return false }; coordinate = scanner.geoCoordinate(); return coordinate != nil }
            if key.isKey("distanceMeters") { guard distance == nil else { return false }; distance = scanner.double(); return distance != nil }
            if key.isKey("nodeID") { guard nodeID == nil else { return false }; nodeID = scanner.int(); return nodeID != nil }
            return scanner.skip()
        }), let wayID, let edgeIndex, let fraction, let coordinate, let distance, let nodeID else { return nil }
        return NetworkSnap(wayID: Int64(wayID), edgeIndex: edgeIndex, fraction: fraction, coordinate: coordinate, distanceMeters: distance, nodeID: Int64(nodeID))
    }

    mutating func networkPath() -> NetworkPath? {
        var id: UUID?, mode: RoadMode?, waypoints: [Int64]?, nodes: [Int64]?, ways: [Int64]?, geometry: [GeoCoordinate]?
        var distance: Double?, cost: Double?, minimum: Double?, legs: [Double]?, feasible: Bool??, method: String?, assumptions: [String]?
        var driving: [Int]??, nonDriving: [Int]??, access: NetworkPath.AccessWalk??
        guard object({ key, scanner in
            if key.isKey("id") { guard id == nil else { return false }; id = scanner.uuid(); return id != nil }
            if key.isKey("mode") { guard mode == nil else { return false }; mode = scanner.rawEnum(RoadMode.self); return mode != nil }
            if key.isKey("waypointNodeIDs") { guard waypoints == nil else { return false }; waypoints = scanner.array { $0.int().map { Int64($0) } }; return waypoints != nil }
            if key.isKey("nodeIDs") { guard nodes == nil else { return false }; nodes = scanner.array { $0.int().map { Int64($0) } }; return nodes != nil }
            if key.isKey("wayIDs") { guard ways == nil else { return false }; ways = scanner.array { $0.int().map { Int64($0) } }; return ways != nil }
            if key.isKey("geometry") { guard geometry == nil else { return false }; geometry = scanner.array { $0.geoCoordinate() }; return geometry != nil }
            if key.isKey("distanceMeters") { guard distance == nil else { return false }; distance = scanner.double(); return distance != nil }
            if key.isKey("matchingCost") { guard cost == nil else { return false }; cost = scanner.double(); return cost != nil }
            if key.isKey("minimumDurationUnderProfile") { guard minimum == nil else { return false }; minimum = scanner.double(); return minimum != nil }
            if key.isKey("minimumLegDurations") { guard legs == nil else { return false }; legs = scanner.array { $0.double() }; return legs != nil }
            if key.isKey("feasibleUnderProfile") { guard feasible == nil else { return false }; feasible = scanner.optional { $0.bool() }; return feasible != nil }
            if key.isKey("method") { guard method == nil else { return false }; method = scanner.string(); return method != nil }
            if key.isKey("assumptions") { guard assumptions == nil else { return false }; assumptions = scanner.array { $0.string() }; return assumptions != nil }
            if key.isKey("matchedDrivingVertexIndices") { guard driving == nil else { return false }; driving = scanner.optional { $0.array { $0.int() } }; return driving != nil }
            if key.isKey("matchedNonDrivingVertexIndices") { guard nonDriving == nil else { return false }; nonDriving = scanner.optional { $0.array { $0.int() } }; return nonDriving != nil }
            if key.isKey("accessWalk") { guard access == nil else { return false }; access = scanner.optional { $0.decoded(NetworkPath.AccessWalk.self) }; return access != nil }
            return scanner.skip()
        }), let id, let mode, let waypoints, let nodes, let ways, let geometry, let distance, let cost, let minimum, let legs, let method, let assumptions
        else { return nil }
        return NetworkPath(id: id, mode: mode, waypointNodeIDs: waypoints, nodeIDs: nodes, wayIDs: ways, geometry: geometry, distanceMeters: distance,
                           matchingCost: cost, minimumDurationUnderProfile: minimum, minimumLegDurations: legs, feasibleUnderProfile: feasible ?? nil,
                           method: method, assumptions: assumptions, matchedDrivingVertexIndices: driving ?? nil,
                           matchedNonDrivingVertexIndices: nonDriving ?? nil, accessWalk: access ?? nil)
    }

    mutating func roadRouteOption() -> RoadRouteOption? {
        var path: NetworkPath?, snaps: [NetworkSnap]?
        var pedestrian: PedestrianRoadMatch??, comparison: WalkwayComparison??, conflict: WalkwayAnchorConflict??
        guard object({ key, scanner in
            if key.isKey("path") { guard path == nil else { return false }; path = scanner.element(NetworkPath.self) { $0.networkPath() }; return path != nil }
            if key.isKey("snaps") { guard snaps == nil else { return false }; snaps = scanner.array { $0.element(NetworkSnap.self) { $0.networkSnap() } }; return snaps != nil }
            if key.isKey("pedestrianMatch") { guard pedestrian == nil else { return false }; pedestrian = scanner.optional { $0.decoded(PedestrianRoadMatch.self) }; return pedestrian != nil }
            if key.isKey("walkwayComparison") { guard comparison == nil else { return false }; comparison = scanner.optional { $0.decoded(WalkwayComparison.self) }; return comparison != nil }
            if key.isKey("walkwayAnchorConflict") { guard conflict == nil else { return false }; conflict = scanner.optional { $0.decoded(WalkwayAnchorConflict.self) }; return conflict != nil }
            return scanner.skip()
        }), let path, let snaps else { return nil }
        return RoadRouteOption(path: path, snaps: snaps, pedestrianMatch: pedestrian ?? nil, walkwayComparison: comparison ?? nil,
                               walkwayAnchorConflict: conflict ?? nil)
    }
}

enum FastRoadRows {
    /// The `options` of a stored proposal row, read by hand; nil where the row is not plain (or the readers are off), and the caller decodes it.
    static func options(in row: Data) -> [RoadRouteOption]? {
        guard Database.fastRowsEnabled else { return nil }
        return row.withUnsafeBytes { raw -> [RoadRouteOption]? in
            var scanner = RowScanner(raw)
            var options: [RoadRouteOption]?
            guard scanner.object({ key, scanner in
                if key.isKey("options") {
                    guard options == nil else { return false }
                    options = scanner.array { $0.element(RoadRouteOption.self) { $0.roadRouteOption() } }
                    return options != nil
                }
                return scanner.skip()
            }), scanner.atEnd() else { return nil }
            return options
        }
    }
}

// A stored proposal row read whole by hand. `JSONDecoder` parses the entire row (its roads too, 7 KB or so) before it reads a field;
// here the roads are passed over and kept as bytes for `LazyRoadOptions`, the track points are read by `FastJSONReader`, and a field
// that is not plain (an escaped text, a value of another kind, a repeated key, a missing required key) sends the row to `JSONDecoder`.
extension RoadRouteProposal: FastRowDecodable {
    static func fastDecode(_ row: Data) -> RoadRouteProposal? {
        guard let points = FastJSONReader.observations(forKey: "points", in: row) else { return nil }
        return row.withUnsafeBytes { raw -> RoadRouteProposal? in
            var scanner = RowScanner(raw)
            var id: UUID?, tripID: UUID?, analysisID: UUID?, signature: String?, movementID: UUID?, datasetID: UUID?, digest: String?
            var mode: RoadMode?, snap: Double?, request: String?, partial: Bool?, createdAt: Date?
            var sawPoints = false, sawOptions = false
            var reason: String??, supporting: [TrackObservation]??, retryOf: UUID??, carried: UUID??, timing: String??, routeStart: Date??
            var discontinuity: Bool??, adjustments: [RoadPositionAdjustment]??, nodeRules: String??, openedWays: [Int64]??, otherAreas: [RoadRouteProposal.Area]??
            var joined: String??, ownerDigest: String??, groundUnread: Bool??, widened: String??, access: String??
            guard scanner.object({ key, scanner in
                if key.isKey("id") { guard id == nil else { return false }; id = scanner.uuid(); return id != nil }
                if key.isKey("tripID") { guard tripID == nil else { return false }; tripID = scanner.uuid(); return tripID != nil }
                if key.isKey("analysisID") { guard analysisID == nil else { return false }; analysisID = scanner.uuid(); return analysisID != nil }
                if key.isKey("analysisSignature") { guard signature == nil else { return false }; signature = scanner.string(); return signature != nil }
                if key.isKey("movementID") { guard movementID == nil else { return false }; movementID = scanner.uuid(); return movementID != nil }
                if key.isKey("datasetID") { guard datasetID == nil else { return false }; datasetID = scanner.uuid(); return datasetID != nil }
                if key.isKey("datasetDigest") { guard digest == nil else { return false }; digest = scanner.string(); return digest != nil }
                if key.isKey("mode") { guard mode == nil else { return false }; mode = scanner.rawEnum(RoadMode.self); return mode != nil }
                if key.isKey("maximumSnapDistance") { guard snap == nil else { return false }; snap = scanner.double(); return snap != nil }
                if key.isKey("requestSignature") { guard request == nil else { return false }; request = scanner.string(); return request != nil }
                if key.isKey("points") { guard !sawPoints else { return false }; sawPoints = true; return scanner.skip() }
                if key.isKey("isPartial") { guard partial == nil else { return false }; partial = scanner.bool(); return partial != nil }
                if key.isKey("options") { guard !sawOptions else { return false }; sawOptions = true; return scanner.skip() }
                if key.isKey("createdAt") { guard createdAt == nil else { return false }; createdAt = scanner.date(); return createdAt != nil }
                if key.isKey("unknownReason") { guard reason == nil else { return false }; reason = scanner.optionalString(); return reason != nil }
                if key.isKey("supportingTrackPoints") {
                    guard supporting == nil else { return false }
                    // The same hand reader as the points (wherever the key stands in the row); what it cannot read, JSONDecoder does.
                    if let fast = FastJSONReader.observations(forKey: "supportingTrackPoints", in: row) { supporting = .some(fast); return scanner.skip() }
                    supporting = scanner.optional { $0.decoded([TrackObservation].self) }; return supporting != nil
                }
                if key.isKey("walkingSearchRetryOf") { guard retryOf == nil else { return false }; retryOf = scanner.optional { $0.uuid() }; return retryOf != nil }
                if key.isKey("carriedFromProposalID") { guard carried == nil else { return false }; carried = scanner.optional { $0.uuid() }; return carried != nil }
                if key.isKey("drivingTimingVersion") { guard timing == nil else { return false }; timing = scanner.optionalString(); return timing != nil }
                if key.isKey("routeStart") { guard routeStart == nil else { return false }; routeStart = scanner.optional { $0.date() }; return routeStart != nil }
                if key.isKey("networkDiscontinuity") { guard discontinuity == nil else { return false }; discontinuity = scanner.optional { $0.bool() }; return discontinuity != nil }
                if key.isKey("positionAdjustments") {
                    guard adjustments == nil else { return false }
                    adjustments = scanner.optional { $0.decoded([RoadPositionAdjustment].self) }; return adjustments != nil
                }
                if key.isKey("nodeRulesVersion") { guard nodeRules == nil else { return false }; nodeRules = scanner.optionalString(); return nodeRules != nil }
                if key.isKey("openedEndWayIDs") {
                    guard openedWays == nil else { return false }
                    openedWays = scanner.optional { $0.array { $0.int().map { Int64($0) } } }; return openedWays != nil
                }
                if key.isKey("otherAreas") { guard otherAreas == nil else { return false }; otherAreas = scanner.optional { $0.decoded([RoadRouteProposal.Area].self) }; return otherAreas != nil }
                if key.isKey("joinedAreasVersion") { guard joined == nil else { return false }; joined = scanner.optionalString(); return joined != nil }
                if key.isKey("ownerRequestDigest") { guard ownerDigest == nil else { return false }; ownerDigest = scanner.optionalString(); return ownerDigest != nil }
                if key.isKey("ownerGroundUnread") { guard groundUnread == nil else { return false }; groundUnread = scanner.optional { $0.bool() }; return groundUnread != nil }
                if key.isKey("widenedGroundBuild") { guard widened == nil else { return false }; widened = scanner.optionalString(); return widened != nil }
                if key.isKey("accessLegsVersion") { guard access == nil else { return false }; access = scanner.optionalString(); return access != nil }
                return scanner.skip()
            }), scanner.atEnd(), sawPoints, sawOptions, let id, let tripID, let analysisID, let signature, let movementID, let datasetID, let digest,
                let mode, let snap, let request, let partial, let createdAt else { return nil }
            var proposal = RoadRouteProposal(id: id, tripID: tripID, analysisID: analysisID, analysisSignature: signature, movementID: movementID,
                datasetID: datasetID, datasetDigest: digest, mode: mode, maximumSnapDistance: snap, requestSignature: request, points: points,
                isPartial: partial, lazyOptions: LazyRoadOptions(row: row), unknownReason: reason ?? nil, createdAt: createdAt)
            proposal.supportingTrackPoints = supporting ?? nil; proposal.walkingSearchRetryOf = retryOf ?? nil
            proposal.carriedFromProposalID = carried ?? nil; proposal.drivingTimingVersion = timing ?? nil; proposal.routeStart = routeStart ?? nil
            proposal.networkDiscontinuity = discontinuity ?? nil; proposal.positionAdjustments = adjustments ?? nil
            proposal.nodeRulesVersion = nodeRules ?? nil; proposal.openedEndWayIDs = openedWays ?? nil; proposal.otherAreas = otherAreas ?? nil
            proposal.joinedAreasVersion = joined ?? nil; proposal.ownerRequestDigest = ownerDigest ?? nil; proposal.ownerGroundUnread = groundUnread ?? nil
            proposal.widenedGroundBuild = widened ?? nil; proposal.accessLegsVersion = access ?? nil
            return proposal
        }
    }
}
