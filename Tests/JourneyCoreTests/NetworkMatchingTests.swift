import Foundation
import Testing
@testable import JourneyCore

struct NetworkMatchingTests {
    @Test func busyRailTerminalsRetainTheForwardShapeWhenReverseIsCloser() throws {
        // Two independent directional shapes approach both stations. Short
        // terminal tracks are even closer than the useful forward route.
        let coordinates: [(Double, Double)] = [
            (0, 0), (0, 0.01), (0.00015, 0), (0.001, 0.005), (0.00015, 0.01),
            (0.00002, -0.0001), (0.00002, 0.0001), (0.00004, -0.0001), (0.00004, 0.0001),
            (0.00002, 0.0099), (0.00002, 0.0101), (0.00004, 0.0099), (0.00004, 0.0101)]
        let nodes = try Dictionary(uniqueKeysWithValues: coordinates.enumerated().map { index, point in
            let id = Int64(index + 1)
            return (id, NetworkNode(id: id, coordinate: try .init(latitude: point.0, longitude: point.1), tags: [:]))
        })
        let tags = ["railway": "rail", "oneway": "yes"]
        let network = RoadNetwork(nodes: nodes, ways: [
            .init(id: 1, nodeIDs: [2, 1], tags: tags), .init(id: 2, nodeIDs: [3, 4, 5], tags: tags),
            .init(id: 3, nodeIDs: [6, 7], tags: tags), .init(id: 4, nodeIDs: [8, 9], tags: tags),
            .init(id: 5, nodeIDs: [10, 11], tags: tags), .init(id: 6, nodeIDs: [12, 13], tags: tags)], restrictions: [], warnings: [])
        let source = UUID(), time = Date(timeIntervalSince1970: 1_781_395_200)
        let observations = [1, 2].map { index in
            TrackObservation(sourceID: source, segmentID: "authored-directional-shapes", timestamp: time.addingTimeInterval(Double(index) * 600),
                             coordinate: nodes[Int64(index)]!.coordinate, accuracyMeters: 5, origin: .recordedTrack, sourcePath: "synthetic")
        }
        let paths = try TransportNetworkRouter.candidates(in: network, mode: .rail, points: observations, maximumSnapDistance: 50)
        let path = try #require(paths.first { $0.feasibleUnderProfile })
        #expect(path.wayIDs.allSatisfy { $0 == 2 })
        #expect(path.geometry.contains(nodes[4]!.coordinate))
    }

    @Test func denseDisconnectedFootwayDoesNotCrowdOutReachableStreet() throws {
        var nodes: [Int64: NetworkNode] = [:]
        nodes[1] = NetworkNode(id: 1, coordinate: try GeoCoordinate(latitude: 0, longitude: 0), tags: [:])
        nodes[2] = NetworkNode(id: 2, coordinate: try GeoCoordinate(latitude: 0, longitude: 0.004), tags: [:])
        var ring: [Int64] = []
        for index in 0..<24 {
            let angle = Double(index) * 2 * .pi / 24, id = Int64(index + 10)
            nodes[id] = NetworkNode(id: id, coordinate: try GeoCoordinate(
                latitude: 0.0003 + cos(angle) * 0.00003, longitude: 0.002 + sin(angle) * 0.00003), tags: [:])
            ring.append(id)
        }
        ring.append(ring[0])
        let ways = [NetworkWay(id: 1, nodeIDs: [1, 2], tags: ["highway": "residential"]),
                    NetworkWay(id: 2, nodeIDs: ring, tags: ["highway": "footway"])]
        let network = RoadNetwork(nodes: nodes, ways: ways, restrictions: [], warnings: [])
        let coordinates = try [(0, 0.0002), (0.0003, 0.002), (0, 0.0038)].map {
            try GeoCoordinate(latitude: $0.0, longitude: $0.1)
        }
        let attachment = try NetworkSnapper.attach(coordinates, to: network, mode: .walking,
            maximumDistance: 50, selection: .componentCoverage)
        #expect(attachment.snaps[1].first?.wayID == 2) // retain the closest location hypothesis
        #expect(attachment.snaps[1].contains { $0.wayID == 1 }) // keep a connected alternative too
        #expect(attachment.snaps.allSatisfy { $0.count <= 3 && $0.allSatisfy { $0.distanceMeters <= 50 } })
        let choices = attachment.snaps.map { Dictionary($0.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min) }
        let path = try #require(try RoadRouter.matchedCandidates(in: attachment.network,
            waypointChoices: choices, mode: .walking, limit: 1).first)
        #expect(path.wayIDs.allSatisfy { $0 == 1 })
        #expect(network.nodes.count == 26 && network.ways[1].nodeIDs == ring)
        // Saved portable plan routes keep the exact legacy selection, including an unknown path.
        let legacy = try NetworkSnapper.attach(coordinates, to: network, mode: .walking, maximumDistance: 50)
        let oldChoices = legacy.snaps.map { Dictionary($0.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min) }
        #expect(legacy.snaps[1].allSatisfy { $0.wayID == 2 })
        #expect(try RoadRouter.matchedCandidates(in: legacy.network, waypointChoices: oldChoices,
            mode: .walking, limit: 1).isEmpty)
        // Precise single-candidate requests must retain their original nearest-only meaning.
        let nearest = try NetworkSnapper.attach(coordinates, to: network, mode: .walking,
            maximumDistance: 50, candidatesPerPoint: 1)
        #expect(nearest.snaps[1].count == 1 && nearest.snaps[1][0].wayID == 2)
    }

    @Test func denseMatchingChoosesConnectedAlternativeInsteadOfNearestDeadEnd() throws {
        let xml = """
        <osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.002'/><node id='3' lat='0.002' lon='0.002'/>
        <node id='4' lat='0.00003' lon='0.0009'/><node id='5' lat='0.00003' lon='0.0011'/>
        <way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way>
        <way id='20'><nd ref='4'/><nd ref='5'/><tag k='highway' v='residential'/></way></osm>
        """
        let network = try OSMNetworkParser.parse(Data(xml.utf8))
        let coordinates = try [(0.00002, 0.0002), (0.00003, 0.001), (0.00002, 0.0018), (0.0002, 0.00202), (0.001, 0.00202), (0.0018, 0.00202)].map { try GeoCoordinate(latitude: $0.0, longitude: $0.1) }
        let attachment = try NetworkSnapper.attach(coordinates, to: network, mode: .walking, maximumDistance: 10)
        #expect(attachment.snaps[1].first?.wayID == 20)
        let choices = attachment.snaps.map { group in Dictionary(group.map { ($0.nodeID, $0.distanceMeters) }, uniquingKeysWith: min) }
        let path = try #require(try RoadRouter.matchedCandidates(in: attachment.network, waypointChoices: choices, mode: .walking, legDurations: Array(repeating: 60, count: 5)).first)
        #expect(path.wayIDs.allSatisfy { $0 == 10 })
        #expect(path.geometry.contains(network.nodes[2]!.coordinate))
        #expect(path.waypointNodeIDs.count == coordinates.count)
        #expect(attachment.snaps[1].contains { $0.nodeID == path.waypointNodeIDs[1] && $0.wayID == 10 })
        #expect(path.feasibleUnderProfile == true)
        #expect(path.minimumLegDurations.count == 5)
        #expect(abs(path.minimumLegDurations.reduce(0, +) - path.minimumDurationUnderProfile) < 0.000001)
    }

    @Test func midEdgeAttachmentFollowsCornersAndPreservesOriginalGraph() throws {
        let network = try OSMNetworkParser.parse(Data("<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.002'/><node id='3' lat='0.002' lon='0.002'/><way id='10'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way></osm>".utf8))
        let coordinates = [try GeoCoordinate(latitude: 0.00002, longitude: 0.001), try GeoCoordinate(latitude: 0.001, longitude: 0.00202)]
        let attachment = try NetworkSnapper.attach(coordinates, to: network, mode: .walking, maximumDistance: 10, candidatesPerPoint: 1)
        #expect(attachment.snaps.allSatisfy { $0.count == 1 })
        #expect(attachment.snaps.allSatisfy { $0[0].distanceMeters < 3 })
        #expect(network.nodes.count == 3 && network.ways[0].nodeIDs == [1, 2, 3])
        #expect(attachment.network.nodes.count == 5)
        let path = try #require(try RoadRouter.candidates(in: attachment.network, waypoints: attachment.nodeChoices.map { $0[0] }, mode: .walking).first)
        #expect(path.nodeIDs.count == 3 && path.nodeIDs[1] == 2)
        #expect(path.geometry[1] == network.nodes[2]?.coordinate)
        #expect(path.distanceMeters > GeoMath.distance(coordinates[0], coordinates[1]))
        let unknown = try NetworkSnapper.attach([try GeoCoordinate(latitude: 1, longitude: 1)], to: network, mode: .walking, maximumDistance: 10)
        #expect(unknown.nodeChoices == [[]])
    }

    @Test func sphericalProjectionAndIndexHandleDatelinePolesAndArcBulge() throws {
        for (a, b) in [
            (try GeoCoordinate(latitude: 0, longitude: 179.99), try GeoCoordinate(latitude: 0, longitude: -179.99)),
            (try GeoCoordinate(latitude: 89.9, longitude: -45), try GeoCoordinate(latitude: 89.9, longitude: 45)),
            (try GeoCoordinate(latitude: 45, longitude: -45), try GeoCoordinate(latitude: 45, longitude: 45))
        ] {
            let midpoint = try #require(GeoMath.interpolate(a, b, fraction: 0.5))
            let network = RoadNetwork(nodes: [1: NetworkNode(id: 1, coordinate: a, tags: [:]), 2: NetworkNode(id: 2, coordinate: b, tags: [:])], ways: [NetworkWay(id: 10, nodeIDs: [1, 2], tags: ["highway": "residential"])], restrictions: [], warnings: [])
            let result = try NetworkSnapper.attach([midpoint], to: network, mode: .walking, maximumDistance: 1, candidatesPerPoint: 1)
            let snap = try #require(result.snaps.first?.first)
            #expect(snap.distanceMeters < 0.01)
            #expect(abs(snap.fraction - 0.5) < 0.00001)
        }
    }

    @Test func indexedMatchingFindsInteriorOfLargeNetworkAndRespectsAccess() throws {
        var nodes: [Int64: NetworkNode] = [:], ways: [NetworkWay] = []
        for index in 0..<2000 {
            let id = Int64(index * 2 + 1)
            nodes[id] = NetworkNode(id: id, coordinate: try GeoCoordinate(latitude: 0, longitude: 100 + Double(index) * 0.01), tags: [:])
            nodes[id + 1] = NetworkNode(id: id + 1, coordinate: try GeoCoordinate(latitude: 0, longitude: 100.009 + Double(index) * 0.01), tags: [:])
            ways.append(NetworkWay(id: Int64(index), nodeIDs: [id, id + 1], tags: ["highway": "residential"]))
        }
        let network = RoadNetwork(nodes: nodes, ways: ways, restrictions: [], warnings: [])
        let coordinate = try GeoCoordinate(latitude: 0.00001, longitude: 110.0045)
        let result = try NetworkSnapper.attach(Array(repeating: coordinate, count: 20), to: network, mode: .driving, maximumDistance: 5, candidatesPerPoint: 1)
        #expect(result.snaps.allSatisfy { $0.first?.wayID == 1000 })
        #expect(Set(result.nodeChoices.flatMap { $0 }).count == 1)
        #expect(result.network.nodes.count == nodes.count + 1)
        let steps = RoadNetwork(nodes: nodes, ways: [NetworkWay(id: 10, nodeIDs: [2001, 2002], tags: ["highway": "steps"])], restrictions: [], warnings: [])
        #expect(try NetworkSnapper.attach([coordinate], to: steps, mode: .cycling, maximumDistance: 5).nodeChoices == [[]])
    }
}
