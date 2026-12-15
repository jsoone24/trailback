import Foundation
import Testing
@testable import JourneyCore

struct RoutingTests {
    @Test func ferryFailureSeparatesUnmatchedDisconnectedAndTimingConstraints() throws {
        let xml = """
        <osm>
        <node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.001'/>
        <node id='3' lat='0' lon='0.01'/><node id='4' lat='0' lon='0.011'/>
        <way id='10'><nd ref='1'/><nd ref='2'/><tag k='route' v='ferry'/></way>
        <way id='20'><nd ref='3'/><nd ref='4'/><tag k='route' v='ferry'/></way>
        </osm>
        """
        let graph = try OSMNetworkParser.parse(Data(xml.utf8), includeTransportWays: true)
        let sourceID = UUID()
        func evaluate(_ longitude: Double, elapsed: TimeInterval = 60) throws -> (paths: [TransportNetworkPath], failure: String?, kind: TransportNetworkRouter.FailureKind?) {
            let points = try [(0.0, 0.0), (longitude, elapsed)].map { lon, time in
                TrackObservation(sourceID: sourceID, segmentID: "synthetic",
                    timestamp: Date(timeIntervalSince1970: time), coordinate: try GeoCoordinate(latitude: 0, longitude: lon),
                    accuracyMeters: 1, origin: .recordedTrack, sourcePath: "synthetic")
            }
            return try TransportNetworkRouter.evaluate(in: graph, mode: .ferry, points: points, maximumSnapDistance: 5)
        }
        let unmatched = try evaluate(0.005)
        #expect(unmatched.kind == .unmatchedObservations)
        #expect(unmatched.paths.isEmpty && unmatched.failure?.contains("2개 중 1개") == true)
        let disconnected = try evaluate(0.011)
        #expect(disconnected.kind == .disconnected)
        #expect(disconnected.paths.isEmpty && disconnected.failure?.contains("기록 순서대로") == true)
        let tooFast = try evaluate(0.001, elapsed: 1)
        #expect(tooFast.kind == .infeasibleTime)
        #expect(!tooFast.paths.isEmpty && tooFast.failure?.contains("기록된 시각") == true)
        #expect(try evaluate(0.001).failure == nil)
    }

    @Test func ferryRelationRetainsPhysicalWaysWithoutAddingRoadsOrPlatforms() throws {
        let xml = """
        <osm>
        <node id='1' lat='0' lon='0'/><node id='2' lat='0.001' lon='0.001'/><node id='3' lat='0' lon='0.002'/>
        <way id='10'><nd ref='1'/><nd ref='2'/></way>
        <way id='11'><nd ref='2'/><nd ref='3'/></way>
        <way id='12'><nd ref='1'/><nd ref='3'/><tag k='highway' v='service'/></way>
        <way id='13'><nd ref='1'/><nd ref='3'/></way>
        <way id='14'><nd ref='1'/><nd ref='3'/><tag k='waterway' v='river'/></way>
        <way id='15'><nd ref='1'/><nd ref='3'/></way>
        <relation id='20'><member type='way' ref='10' role=''/><member type='way' ref='11' role=''/>
        <member type='way' ref='12' role=''/><member type='way' ref='13' role='platform'/>
        <member type='way' ref='14' role=''/><tag k='type' v='route'/><tag k='route' v='ferry'/></relation>
        <relation id='21'><member type='way' ref='15' role=''/><tag k='type' v='route'/>
        <tag k='route' v='ferry'/><tag k='access' v='private'/></relation>
        </osm>
        """
        let data = Data(xml.utf8)
        #expect(try OSMNetworkParser.parse(data).ways.map(\.id) == [12])
        let imported = try OSMNetworkParser.parse(data, includeTransportWays: true)
        let ferry = TransportNetworkRouter.topology(in: imported, mode: .ferry)
        #expect(ferry.ways.map(\.id) == [10, 11])
        let path = try #require(try RoadRouter.candidates(in: ferry, waypoints: [1, 3], mode: .driving).first)
        #expect(path.nodeIDs == [1, 2, 3])
        #expect(path.geometry.count == 3)
    }

    @Test func sameWayUTurnAndRepeatedSamplesDoNotEraseTurnOrTimingState() throws {
        let xml = """
        <osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.001'/><node id='3' lat='0' lon='0.002'/>
        <way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way>
        <relation id='20'><member type='way' ref='10' role='from'/><member type='node' ref='2' role='via'/><member type='way' ref='10' role='to'/><tag k='type' v='restriction'/><tag k='restriction' v='no_u_turn'/></relation></osm>
        """
        let network = try OSMNetworkParser.parse(Data(xml.utf8))
        let detour = try #require(try RoadRouter.candidates(in: network, waypoints: [1, 2, 1], mode: .driving, limit: 1).first)
        #expect(detour.nodeIDs == [1, 2, 3, 2, 1])
        let repeated = try #require(try RoadRouter.candidates(in: network, waypoints: [1, 1, 2, 2, 3], mode: .driving, legDurations: [1, 12, 1, 12], limit: 1).first)
        #expect(repeated.nodeIDs == [1, 2, 3])
        #expect(repeated.minimumLegDurations.count == 4)
        #expect(repeated.minimumLegDurations[0] == 0 && repeated.minimumLegDurations[2] == 0)
        #expect(repeated.feasibleUnderProfile == true)
        let conditional = xml.replacingOccurrences(of: "k='restriction' v='no_u_turn'", with: "k='restriction:foot:conditional' v='no_entry @ (Mo-Fr)'")
        let conditionalNetwork = try OSMNetworkParser.parse(Data(conditional.utf8))
        #expect(try RoadRouter.candidates(in: conditionalNetwork, waypoints: [1, 3], mode: .walking).isEmpty)
        #expect(try RoadRouter.candidates(in: conditionalNetwork, waypoints: [1, 3], mode: .driving).count == 1)
    }

    static let networkXML = """
    <osm version='0.6'>
    <node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.001'/><node id='3' lat='0.001' lon='0.001'/>
    <node id='4' lat='0.001' lon='0'/><node id='5' lat='0.0005' lon='0.0005'/><node id='6' lat='0.002' lon='0.001'/>
    <way id='10'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/><tag k='oneway' v='yes'/><tag k='maxspeed' v='30'/></way>
    <way id='11'><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way>
    <way id='12'><nd ref='1'/><nd ref='4'/><nd ref='3'/><tag k='highway' v='residential'/></way>
    <way id='13'><nd ref='1'/><nd ref='5'/><nd ref='3'/><tag k='highway' v='steps'/></way>
    <way id='14'><nd ref='2'/><nd ref='6'/><nd ref='3'/><tag k='highway' v='residential'/></way>
    <way id='15'><nd ref='1'/><nd ref='3'/><tag k='highway' v='residential'/><tag k='access' v='private'/></way>
    <way id='16'><nd ref='1'/><nd ref='3'/><tag k='highway' v='residential'/><tag k='access:conditional' v='yes @ (Mo-Fr)'/></way>
    </osm>
    """

    @Test func networkGeometryAlternativesAndModeSpecificPathsAreRealEdges() throws {
        let network = try OSMNetworkParser.parse(Data(Self.networkXML.utf8))
        let walking = try #require(try RoadRouter.candidates(in: network, waypoints: [1, 3], mode: .walking).first)
        #expect(walking.nodeIDs == [1, 5, 3])
        #expect(walking.wayIDs == [13, 13])
        let driving = try RoadRouter.candidates(in: network, waypoints: [1, 3], mode: .driving, elapsedSeconds: 60)
        #expect(driving.count >= 2)
        #expect(driving.allSatisfy { !$0.wayIDs.contains(13) && !$0.wayIDs.contains(15) && !$0.wayIDs.contains(16) })
        #expect(driving.allSatisfy { $0.geometry.count == $0.nodeIDs.count && $0.geometry.count > 2 })
        #expect(driving.allSatisfy { $0.distanceMeters > GeoMath.distance(network.nodes[1]!.coordinate, network.nodes[3]!.coordinate) })
        let cycling = try #require(try RoadRouter.candidates(in: network, waypoints: [1, 3], mode: .cycling).first)
        #expect(!cycling.wayIDs.contains(13))
        let reverse = try #require(try RoadRouter.candidates(in: network, waypoints: [2, 1], mode: .driving).first)
        #expect(reverse.nodeIDs != [2, 1])
        #expect(!reverse.wayIDs.contains(10))
        let infeasible = try #require(try RoadRouter.candidates(in: network, waypoints: [1, 3], mode: .walking, elapsedSeconds: 1).first)
        #expect(infeasible.feasibleUnderProfile == false)
        #expect(infeasible.minimumDurationUnderProfile > 1)
    }

    @Test func orderedSamplesRespectTurnRestrictionsAcrossIntermediateWaypoints() throws {
        let restriction = "<relation id='100'><member type='way' ref='10' role='from'/><member type='node' ref='2' role='via'/><member type='way' ref='11' role='to'/><tag k='type' v='restriction'/><tag k='restriction' v='no_right_turn'/></relation>"
        // Force approach through way10; otherwise an earlier loop through node3 is a legal shorter alternative.
        let forcedApproach = Self.networkXML.replacingOccurrences(of: "<way id='12'>", with: "<way id='12'><tag k='access' v='no'/>")
        let xml = forcedApproach.replacingOccurrences(of: "</osm>", with: restriction + "</osm>")
        let network = try OSMNetworkParser.parse(Data(xml.utf8))
        let road = try #require(try RoadRouter.candidates(in: network, waypoints: [1, 2, 3], mode: .driving, limit: 1).first)
        #expect(road.nodeIDs == [1, 2, 6, 3])
        #expect(road.wayIDs == [10, 14, 14])
        let foot = try #require(try RoadRouter.candidates(in: network, waypoints: [1, 2, 3], mode: .walking, limit: 1).first)
        #expect(foot.nodeIDs == [1, 2, 3])
        let localTimeFailure = try #require(try RoadRouter.candidates(in: network, waypoints: [1, 2, 3], mode: .walking, elapsedSeconds: 1000, legDurations: [1, 999], limit: 1).first)
        #expect(localTimeFailure.minimumDurationUnderProfile < 1000)
        #expect(localTimeFailure.feasibleUnderProfile == false)
        let unsupported = restriction.replacingOccurrences(of: "type='node' ref='2'", with: "type='way' ref='12'")
        let incomplete = try OSMNetworkParser.parse(Data(Self.networkXML.replacingOccurrences(of: "</osm>", with: unsupported + "</osm>").utf8))
        #expect(try RoadRouter.candidates(in: incomplete, waypoints: [1, 3], mode: .driving).isEmpty)
    }

    @Test func accessProfilesRespectModesOnewaysAndExplicitRestrictions() {
        #expect(NetworkAccess.directions(tags: ["highway": "residential", "oneway": "yes"], mode: .driving) == [.forward])
        #expect(NetworkAccess.directions(tags: ["highway": "residential", "oneway": "-1"], mode: .cycling) == [.reverse])
        #expect(NetworkAccess.directions(tags: ["highway": "residential", "oneway": "yes"], mode: .walking) == [.forward, .reverse])
        #expect(NetworkAccess.directions(tags: ["highway": "steps"], mode: .driving).isEmpty)
        #expect(NetworkAccess.directions(tags: ["highway": "steps"], mode: .cycling).isEmpty)
        #expect(NetworkAccess.directions(tags: ["highway": "steps"], mode: .walking).count == 2)
        #expect(NetworkAccess.directions(tags: ["highway": "residential", "access": "private"], mode: .driving).isEmpty)
        #expect(NetworkAccess.directions(tags: ["highway": "residential", "access": "no", "foot": "yes"], mode: .walking).count == 2)
        #expect(NetworkAccess.directions(tags: ["highway": "service", "access": "permit", "motor_vehicle": "yes"], mode: .driving).isEmpty)
        #expect(NetworkAccess.directions(tags: ["highway": "service", "vehicle": "permit", "motorcar": "yes"], mode: .driving).isEmpty)
        #expect(NetworkAccess.directions(tags: ["highway": "service", "motor_vehicle": "permit", "foot": "yes"], mode: .walking).count == 2)
        #expect(NetworkAccess.directions(tags: ["highway": "service", "aeroway": "taxiway", "motorcar": "yes"], mode: .driving).isEmpty)
        #expect(NetworkAccess.directions(tags: ["highway": "footway", "aeroway": "jet_bridge", "foot": "yes"], mode: .walking).count == 2)
        #expect(NetworkAccess.directions(tags: ["highway": "residential", "access:conditional": "yes @ (Mo-Fr)"], mode: .driving).isEmpty)
        #expect(NetworkAccess.directions(tags: ["highway": "residential", "oneway": "reversible"], mode: .driving).isEmpty)
    }

    @Test func barrierNodesFollowDefaultAccessPerMode() {
        func allows(_ tags: [String: String], _ mode: RoadMode) -> Bool {
            NetworkAccess.nodeAllows(NetworkNode(id: 1, coordinate: try! GeoCoordinate(latitude: 0, longitude: 0), tags: tags), mode: mode)
        }
        for barrier in ["toll_booth", "border_control", "entrance", "cattle_grid", "kerb", "height_restrictor", "sally_port"] {
            for mode in RoadMode.allCases {
                #expect(allows(["barrier": barrier], mode), "\(barrier) \(mode)")
                #expect(!allows(["barrier": barrier, "access": "no"], mode), "\(barrier) \(mode) access=no")
                #expect(!allows(["barrier": barrier, "access": "private"], mode), "\(barrier) \(mode) access=private")
            }
        }
        #expect(!allows(["barrier": "toll_booth", "motor_vehicle": "no"], .driving))
        #expect(allows(["barrier": "toll_booth", "motor_vehicle": "no"], .walking))
        #expect(!allows(["barrier": "kerb", "foot": "no"], .walking))
        #expect(allows(["barrier": "kerb", "foot": "no"], .driving))
        for barrier in ["bollard", "block", "jersey_barrier", "log"] {
            #expect(!allows(["barrier": barrier], .driving), "\(barrier)")
            #expect(allows(["barrier": barrier], .walking), "\(barrier)")
        }
        #expect(allows(["barrier": "bollard", "motor_vehicle": "yes"], .driving))
        for barrier in ["stile", "turnstile", "kissing_gate"] {
            #expect(allows(["barrier": barrier], .walking), "\(barrier)")
            #expect(!allows(["barrier": barrier], .driving), "\(barrier)")
            #expect(!allows(["barrier": barrier], .cycling), "\(barrier)")
        }
        #expect(!allows(["barrier": "gate"], .driving))
        #expect(!allows(["barrier": "gate"], .walking))
        #expect(allows(["barrier": "gate", "access": "yes"], .driving))
        #expect(allows(["barrier": "lift_gate", "motor_vehicle": "permissive"], .driving))
        #expect(allows(["barrier": "gate", "foot": "yes"], .walking))
        #expect(!allows(["barrier": "gate", "foot": "yes"], .driving))
        #expect(!allows(["barrier": "fence"], .walking))
        #expect(allows(["highway": "crossing"], .driving))
    }

    @Test func passableBarriersOnTheOnlyRoadKeepItConnected() throws {
        let xml = """
        <osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.001'><tag k='barrier' v='toll_booth'/></node>
        <node id='3' lat='0' lon='0.002'><tag k='barrier' v='kerb'/></node><node id='4' lat='0' lon='0.003'/>
        <node id='5' lat='0' lon='-0.001'/><node id='6' lat='0' lon='0.004'/>
        <way id='10'><nd ref='5'/><nd ref='1'/><nd ref='2'/><nd ref='3'/><nd ref='4'/><nd ref='6'/><tag k='highway' v='residential'/></way></osm>
        """
        let network = try OSMNetworkParser.parse(Data(xml.utf8))
        #expect(network.nodes[2]?.tags["barrier"] == "toll_booth")
        let ends = [network.nodes[1]!.coordinate, network.nodes[4]!.coordinate]
        for mode in [RoadMode.driving, .walking] {
            let road = try #require(try RoadRouter.candidates(in: network, waypoints: [1, 4], mode: mode, limit: 1).first, "\(mode)")
            #expect(road.nodeIDs == [1, 2, 3, 4])
            let index = try NetworkSnapper.Index(network: network, mode: mode, selection: .componentCoverage)
            #expect(try !index.attach(ends, maximumDistance: 20).provenDisconnected)
        }
        let closed = try OSMNetworkParser.parse(Data(xml.replacingOccurrences(of: "v='toll_booth'/>", with: "v='toll_booth'/><tag k='access' v='no'/>").utf8))
        for mode in [RoadMode.driving, .walking] {
            #expect(try RoadRouter.candidates(in: closed, waypoints: [1, 4], mode: mode).isEmpty, "\(mode)")
            let index = try NetworkSnapper.Index(network: closed, mode: mode, selection: .componentCoverage)
            #expect(try index.attach(ends, maximumDistance: 20).provenDisconnected)
        }
    }

    @Test func anEmptyRoadSavedUnderEarlierNodeRulesIsLookedForAgain() {
        func proposal(options: [RoadRouteOption]) -> RoadRouteProposal {
            RoadRouteProposal(id: UUID(), tripID: UUID(), analysisID: UUID(), analysisSignature: "a", movementID: UUID(), datasetID: UUID(),
                datasetDigest: "d", mode: .walking, maximumSnapDistance: 100, requestSignature: "r", points: [], isPartial: false,
                options: options, unknownReason: options.isEmpty ? "none" : nil, createdAt: Date(timeIntervalSince1970: 0))
        }
        var empty = proposal(options: [])
        #expect(empty.mayJoinUnderCurrentNodeRules)
        empty.nodeRulesVersion = NetworkAccess.nodeRulesVersion
        #expect(!empty.mayJoinUnderCurrentNodeRules)
        let path = NetworkPath(id: UUID(), mode: .walking, waypointNodeIDs: [], nodeIDs: [], wayIDs: [], geometry: [],
            distanceMeters: 1, matchingCost: 0, minimumDurationUnderProfile: 1, minimumLegDurations: [], feasibleUnderProfile: true,
            method: "synthetic", assumptions: [])
        #expect(!proposal(options: [RoadRouteOption(path: path, snaps: [])]).mayJoinUnderCurrentNodeRules)
    }

    @Test func offlineXMLRetainsWayOrderAndRestrictionRelationsWithoutMissingBridges() throws {
        let xml = """
        <osm version='0.6'><node id='1' lat='10' lon='20'/><node id='2' lat='10.001' lon='20'/><node id='3' lat='10.001' lon='20.001'/>
        <way id='10'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/><tag k='oneway' v='yes'/></way>
        <way id='11'><nd ref='2'/><nd ref='3'/><tag k='highway' v='footway'/></way>
        <way id='12'><nd ref='1'/><nd ref='999'/><nd ref='3'/><tag k='highway' v='residential'/></way>
        <relation id='100'><member type='way' ref='10' role='from'/><member type='node' ref='2' role='via'/><member type='way' ref='11' role='to'/><tag k='type' v='restriction'/><tag k='restriction' v='no_right_turn'/></relation></osm>
        """
        let graph = try OSMNetworkParser.parse(Data(xml.utf8))
        #expect(graph.nodes.count == 3)
        #expect(graph.ways.count == 2)
        #expect(graph.ways.first?.nodeIDs == [1, 2])
        #expect(graph.restrictions.first?.members.count == 3)
        #expect(graph.warnings.contains { $0.contains("missing nodes") })
        let declaration = "<!DOCTYPE osm [<!ENTITY xxe SYSTEM 'file:///etc/passwd'>]><osm>&xxe;</osm>"
        for encoding in [String.Encoding.utf8, .utf16, .utf16LittleEndian, .utf16BigEndian] {
            let payload = try #require(declaration.data(using: encoding))
            do {
                _ = try OSMNetworkParser.parse(payload)
                Issue.record("DTD input unexpectedly parsed")
            } catch {
                #expect(error.localizedDescription.contains("DTD나 엔티티"))
            }
        }
        let utf16 = try #require(Self.networkXML.data(using: .utf16))
        #expect(try OSMNetworkParser.parse(utf16).ways.count == OSMNetworkParser.parse(Data(Self.networkXML.utf8)).ways.count)
        #expect(throws: (any Error).self) { try OSMNetworkParser.parse(Data("<osm><node id='1' lat='91' lon='0'/></osm>".utf8)) }
        #expect(throws: (any Error).self) { try OSMNetworkParser.parse(Data("<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='1'/><way id='3'><nd ref='1'/><nd ref='invalid'/><nd ref='2'/><tag k='highway' v='residential'/></way></osm>".utf8)) }
    }

    /// Neighbours are kept in the byte order of "way:from:to", not numeric order: ':' sorts after
    /// every digit, so "123:…" comes before "12:…", and '-' (virtual nodes) before any digit.
    @Test func edgeOrderIsTheByteOrderOfTheEdgeID() {
        let values: [Int64] = [0, 1, 9, 12, 123, 1_234, 99, 100, -5, -12, -1, Int64.max, Int64.min, 9_876_543_210]
        var ids: [(Int64, Int64, Int64)] = []
        for way in values { for from in [Int64(12), 123, -5, 9] { for to in [Int64(1), 12, 123, -5, Int64.min] { ids.append((way, from, to)) } } }
        func text(_ id: (Int64, Int64, Int64)) -> String { "\(id.0):\(id.1):\(id.2)" }
        let byString = ids.sorted { text($0).utf8.lexicographicallyPrecedes(text($1).utf8) }.map(text)
        let byBytes = ids.sorted(by: RoadRouter.edgeIDPrecedes).map(text)
        #expect(byBytes == byString)
        #expect(ids.sorted { text($0) < text($1) }.map(text) == byString)
        for a in ids.prefix(60) { for b in ids.suffix(60) {
            #expect(RoadRouter.edgeIDPrecedes(a, b) == text(a).utf8.lexicographicallyPrecedes(text(b).utf8))
        } }
    }
}

struct OSMDeclarationScanTests {
    /// The former whole-file look: a zero byte, or `<!` followed by DOCTYPE or ENTITY in any case.
    private func plain(_ bytes: Data) -> Bool {
        guard !bytes.contains(0) else { return false }
        let forbidden = [Array("DOCTYPE".utf8), Array("ENTITY".utf8)]
        var cursor = bytes.startIndex
        while let match = bytes.range(of: Data([0x3C, 0x21]), in: cursor..<bytes.endIndex) {
            let tail = bytes[match.upperBound...]
            if forbidden.contains(where: { word in
                tail.count >= word.count && zip(tail.prefix(word.count), word).allSatisfy { $0 == $1 || $0 == $1 + 32 }
            }) { return false }
            cursor = match.upperBound
        }
        return true
    }

    @Test func piecesLookedAtSideBySideAnswerAsTheWholeFile() {
        let size = 6 * (1 << 20) + 13
        let base = Data(repeating: 0x61, count: size)
        var cases: [Data] = [base]
        // Each mark placed across every piece boundary of six pieces, and at the very ends.
        for mark in ["<!DOCTYPE", "<!entity", "<!Doctyp", "<!-- c -->", "\u{0}"] {
            let bytes = Array(mark.utf8)
            for piece in 1..<6 {
                let boundary = piece * size / 6
                for offset in -bytes.count...1 {
                    var data = base
                    let at = boundary + offset
                    data.replaceSubrange(at..<at + bytes.count, with: bytes)
                    cases.append(data)
                }
            }
            var head = base; head.replaceSubrange(0..<bytes.count, with: bytes); cases.append(head)
            var tail = base; tail.replaceSubrange(size - bytes.count..<size, with: bytes); cases.append(tail)
        }
        for data in cases {
            let expected = plain(data)
            #expect(OSMNetworkParser.holdsNoDeclaration(data, width: 6) == expected)
            #expect(OSMNetworkParser.holdsNoDeclaration(data, width: 1) == expected)
        }
        #expect(OSMNetworkParser.holdsNoDeclaration(Data("<!DOCTYPE".utf8), width: 6) == false)
        #expect(OSMNetworkParser.holdsNoDeclaration(Data(), width: 6))
    }
}
