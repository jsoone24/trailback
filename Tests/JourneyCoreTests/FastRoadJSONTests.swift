import Foundation
import Testing
@testable import JourneyCore

/// The hand-written reader of a proposal row's roads gives what `JSONDecoder` gives.
struct FastRoadJSONTests {
    private struct Row: Codable { var id: UUID; var points: [Double]; var options: [RoadRouteOption]; var tail: String? }
    private struct OnlyOptions: Decodable { let options: [RoadRouteOption] }

    private func options(_ count: Int, seed: UInt64) throws -> [RoadRouteOption] {
        var state = seed
        func next() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) }
        return try (0..<count).map { i in
            let geometry = try (0..<(3 + i % 7)).map { _ in try GeoCoordinate(latitude: -80 + next() * 160, longitude: -170 + next() * 340) }
            var path = NetworkPath(id: UUID(), mode: RoadMode.allCases[i % 3], waypointNodeIDs: [Int64(i), 5_000_000_000 + Int64(i)],
                nodeIDs: (0..<(2 + i % 5)).map { _ in Int64(next() * 1e10) }, wayIDs: [-3, 7, Int64(next() * 1e9)], geometry: geometry,
                distanceMeters: next() * 5000, matchingCost: i % 4 == 0 ? 0 : next(), minimumDurationUnderProfile: 12.5 * Double(i),
                minimumLegDurations: [1, 2.5, next()], feasibleUnderProfile: [nil, true, false][i % 3],
                method: i % 5 == 0 ? "match \"q\" ünï" : "plain", assumptions: i % 2 == 0 ? [] : ["a/b", "c"],
                matchedDrivingVertexIndices: i % 3 == 0 ? [0, 2, 2] : nil, matchedNonDrivingVertexIndices: i % 4 == 1 ? [1] : nil)
            if i % 6 == 2 { path.accessWalk = NetworkPath.AccessWalk(startMeters: 10, endMeters: 20.5) }
            let snaps = try (0..<(i % 4)).map { _ in
                NetworkSnap(wayID: Int64(next() * 1e9), edgeIndex: Int(next() * 50), fraction: next(),
                            coordinate: try GeoCoordinate(latitude: next() * 80, longitude: next() * 170), distanceMeters: next() * 30, nodeID: Int64(next() * 1e10))
            }
            return RoadRouteOption(path: path, snaps: snaps)
        }
    }

    @Test func roadsReadEqualToJSONDecoder() throws {
        for (seed, count) in [(UInt64(1), 1), (2, 40), (3, 200)] {
            let value = Row(id: UUID(), points: [1, 2.5], options: try options(count, seed: seed), tail: "x\"y")
            for pretty in [false, true] {
                let encoder = JSONEncoder()
                if pretty { encoder.outputFormatting = [.prettyPrinted, .sortedKeys] }
                let row = try encoder.encode(value)
                let fast = FastRoadRows.options(in: row)
                #expect(fast == value.options)
                #expect(fast == (try JSONDecoder().decode(OnlyOptions.self, from: row).options))
            }
        }
    }

    @Test func unfamiliarRowsFallBack() throws {
        let row = try JSONEncoder().encode(Row(id: UUID(), points: [], options: try options(5, seed: 9), tail: nil))
        var text = String(decoding: row, as: UTF8.self)
        // An unknown key inside a road is skipped, as JSONDecoder skips it.
        text = text.replacingOccurrences(of: "\"snaps\"", with: "\"extra\":[1,{\"a\":null}],\"snaps\"")
        let data = Data(text.utf8)
        #expect(FastRoadRows.options(in: data) == (try JSONDecoder().decode(OnlyOptions.self, from: data).options))
        // Cut-off bytes and a row with no roads give nil (the caller then decodes).
        #expect(FastRoadRows.options(in: Data(text.utf8.dropLast(5))) == nil)
        #expect(FastRoadRows.options(in: Data("{\"id\":1}".utf8)) == nil)
    }

    @Test func wholeProposalRowsReadEqualToJSONDecoder() throws {
        var state: UInt64 = 5
        func next() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) }
        func point(_ i: Int) throws -> TrackObservation {
            try TrackObservation(sourceID: UUID(), segmentID: "s\(i)", timestamp: Date(timeIntervalSinceReferenceDate: 7e8 + next() * 1e5),
                coordinate: GeoCoordinate(latitude: next() * 80, longitude: next() * 170), accuracyMeters: i % 2 == 0 ? nil : 5, origin: .photoGPS, sourcePath: "p/\(i)")
        }
        for i in 0..<30 {
            var proposal = RoadRouteProposal(id: UUID(), tripID: UUID(), analysisID: UUID(), analysisSignature: i % 7 == 0 ? "sig \"q\"" : "sig", movementID: UUID(),
                datasetID: UUID(), datasetDigest: "d", mode: RoadMode.allCases[i % 3], maximumSnapDistance: 40, requestSignature: "r:\(i)",
                points: try (0..<(2 + i % 5)).map { try point($0) }, isPartial: i % 2 == 0, options: try options(i % 4, seed: UInt64(i + 1)),
                unknownReason: i % 3 == 0 ? nil : "why", createdAt: Date(timeIntervalSinceReferenceDate: 7e8 + Double(i)))
            if i % 3 == 1 { proposal.supportingTrackPoints = try [point(1), point(2)] }
            if i % 4 == 1 { proposal.walkingSearchRetryOf = UUID(); proposal.routeStart = Date(timeIntervalSinceReferenceDate: 7.1e8) }
            if i % 5 == 1 { proposal.networkDiscontinuity = i % 2 == 0; proposal.nodeRulesVersion = "v1"; proposal.openedEndWayIDs = [1, 2, 3_000_000_000] }
            if i % 6 == 1 { proposal.otherAreas = [RoadRouteProposal.Area(id: UUID(), digest: "x")]; proposal.ownerGroundUnread = true }
            let row = try JSONEncoder().encode(proposal)
            let fast = RoadRouteProposal.fastDecode(row)
            let plain = try JSONDecoder().decode(RoadRouteProposal.self, from: row)
            // An escaped text (every seventh row) is read by hand too: the same value JSONDecoder gives.
            #expect(fast == plain)
            #expect(plain == proposal)
        }
    }

    @Test func feasibleOptionReadFromTheRowEqualsTheDecodedRoads() throws {
        for i in 0..<24 {
            let proposal = RoadRouteProposal(id: UUID(), tripID: UUID(), analysisID: UUID(), analysisSignature: "sig", movementID: UUID(),
                datasetID: UUID(), datasetDigest: "d", mode: .driving, maximumSnapDistance: 40, requestSignature: "r:\(i)",
                points: [], isPartial: false, options: try options(i % 5, seed: UInt64(i + 1)), unknownReason: nil, createdAt: Date())
            let row = try JSONEncoder().encode(proposal)
            let read = try JSONDecoder().decode(RoadRouteProposal.self, from: row)
            let expected = proposal.options.contains { $0.path.feasibleUnderProfile == true }
            #expect(read.hasFeasibleOption == expected)
            // The roads were not decoded to answer, and are the same when asked afterwards.
            #expect(read.options == proposal.options)
        }
    }
}
