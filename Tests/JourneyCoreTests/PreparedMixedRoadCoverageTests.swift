import Foundation
import Testing
@testable import JourneyCore

struct PreparedMixedRoadCoverageTests {
    /// The roads' extent of a large mixed network, picked out and looked up side by side, is the extent
    /// of the roads' own network as one thread made it, at every width; a network without roads has none.
    @Test func roadSubsetSideBySideMatchesTheRoadsOwnNetwork() throws {
        var nodes: [Int64: NetworkNode] = [:]
        // Across the antimeridian.
        for id in 0..<20_000 {
            let east = 170 + Double(id / 200) * 0.2
            nodes[Int64(id)] = NetworkNode(id: Int64(id), coordinate: try GeoCoordinate(latitude: -30 + Double(id % 200) * 0.3,
                longitude: east > 180 ? east - 360 : east), tags: [:])
        }
        let kinds: [[String: String]] = [["highway": "residential"], ["railway": "rail"], [:], ["highway": "footway"], ["route": "ferry"]]
        // Ways share nodes, some name nodes the file lacks, and only some are roads.
        let ways = (0..<4_000).map { index in
            NetworkWay(id: Int64(index), nodeIDs: (0..<6).map { Int64((index * 5 + $0 * 7) % 20_500) }, tags: kinds[index % kinds.count])
        }
        let graph = RoadNetwork(nodes: nodes, ways: ways, restrictions: [], warnings: [])
        let roads = ways.filter { $0.tags["highway"] != nil }
        let ids = Set(roads.flatMap(\.nodeIDs))
        let own = try NetworkCoverageExtent(network: RoadNetwork(nodes: nodes.filter { ids.contains($0.key) }, ways: roads, restrictions: [], warnings: []))
        let one = try NetworkCoverageExtent.roadSubset(in: graph, width: 1)
        #expect(one == own)
        #expect(one != (try NetworkCoverageExtent(network: graph)))
        for width in [4, 8] { #expect(try NetworkCoverageExtent.roadSubset(in: graph, width: width) == own) }
        let railOnly = RoadNetwork(nodes: nodes, ways: ways.filter { $0.tags["highway"] == nil }, restrictions: [], warnings: [])
        #expect(try NetworkCoverageExtent.roadSubset(in: railOnly, width: 4) == nil)
    }

    @Test func mixedCoverageSurvivesReopenAndStillRejectsAlteredSourceBytes() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Generated mixed network")
        let file = fixture.root.appendingPathComponent("Mixed.osm")
        let bytes = Data("""
        <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="0.002"/>
        <node id="3" lat="1" lon="1"/><node id="4" lat="1" lon="1.002"/>
        <way id="1"><nd ref="1"/><nd ref="2"/><tag k="highway" v="residential"/></way>
        <way id="2"><nd ref="3"/><nd ref="4"/><tag k="railway" v="rail"/></way></osm>
        """.utf8)
        try bytes.write(to: file)
        let imported = try await library.importNetwork(at: file, origin: .synthetic, includeTransportWays: true)
        let road = try GeoCoordinate(latitude: 0, longitude: 0.001)
        let rail = try GeoCoordinate(latitude: 1, longitude: 1.001)
        let expected = try #require(imported.verifiedRoadSubsetMetadata?.extent)
        #expect(!imported.needsCoveragePreparation && expected.contains(road) && !expected.contains(rail))
        #expect(try await library.networkExtent(datasetID: imported.id).contains(rail))

        let archive = fixture.library.appendingPathComponent("Archive.sqlite")
        let db = try Database(url: archive, create: false)
        try db.execute("""
            UPDATE entities SET payload = CAST(json_set(CAST(payload AS TEXT),
                '$.roadSubsetCoverageV1', json('{"sourceDigest":"unreadable"}'),
                '$.unknownFutureField', 'retained') AS BLOB) WHERE id = ?
            """, [.text(imported.id.uuidString)])
        let legacy = try LibrarySession.open(at: fixture.library)
        let old = try #require(try await legacy.networkDatasets().first)
        #expect(old.needsCoveragePreparation)
        let cacheDir = fixture.root.appendingPathComponent("cache")
        await legacy.useRoadCoverageCache(at: cacheDir)
        #expect(try await legacy.roadNetworkExtent(dataset: old) == expected)
        let memo = RoadCoverageMemo(directory: cacheDir)
        #expect(memo.find(old) == .bounds(expected))
        var otherMode = old
        otherMode.includesTransportWays = false
        #expect(memo.find(otherMode) == nil)
        memo.store(nil, source: otherMode)
        #expect(memo.find(otherMode) == .noRoads && memo.find(old) == .bounds(expected))
        var noMetadata = old
        noMetadata.coverageExtentV1 = nil
        for fullFirst in [true, false] {
            let directory = fixture.root.appendingPathComponent("legacy-\(fullFirst)")
            let first = try LibrarySession.open(at: fixture.library), second = try LibrarySession.open(at: fixture.library)
            await first.useRoadCoverageCache(at: directory); await second.useRoadCoverageCache(at: directory)
            let full: NetworkCoverageExtent, roads: NetworkCoverageExtent?
            if fullFirst {
                full = try await first.networkExtent(dataset: noMetadata)
                roads = try await second.roadNetworkExtent(dataset: noMetadata)
            } else {
                roads = try await first.roadNetworkExtent(dataset: noMetadata)
                full = try await second.networkExtent(dataset: noMetadata)
            }
            #expect(full.contains(rail) && roads == expected)
        }
        // A corrupted hint is a cache miss. A fresh session reconstructs it from verified bytes.
        let cacheFile = cacheDir.appendingPathComponent("road-extents-v1.json")
        var envelopes = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: cacheFile)) as? [[String: Any]])
        for i in envelopes.indices { envelopes[i]["checksum"] = "corrupt" }
        try JSONSerialization.data(withJSONObject: envelopes).write(to: cacheFile)
        #expect(memo.find(old) == nil)
        let fresh = try LibrarySession.open(at: fixture.library)
        await fresh.useRoadCoverageCache(at: cacheDir)
        #expect(try await fresh.roadNetworkExtent(dataset: old) == expected)
        #expect(memo.find(old) == .bounds(expected))
        let cold = try LibrarySession.open(at: fixture.library)
        await cold.useRoadCoverageCache(at: cacheDir)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",
            [.data(Data("changed".utf8)), .text(old.id.uuidString)])
        await #expect(throws: LibraryError.self) { try await cold.roadNetworkExtent(dataset: old) }
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(bytes), .text(old.id.uuidString)])
        #expect(try await legacy.prepareNetworkExtent(datasetID: imported.id))
        let reopened = try LibrarySession.open(at: fixture.library)
        let retained = try #require(try await reopened.networkDatasets().first)
        #expect(!retained.needsCoveragePreparation)
        #expect(try await reopened.roadNetworkExtent(dataset: retained) == expected)
        #expect(try await reopened.rawNetwork(datasetID: imported.id) == bytes)
        #expect(try await reopened.prepareNetworkExtent(datasetID: imported.id) == false)
        let payload = try #require(try db.rows("SELECT payload FROM entities WHERE id = ?",
            [.text(imported.id.uuidString)]).first)
        let fields = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        #expect(fields["unknownFutureField"] as? String == "retained")

        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",
            [.data(Data("broken".utf8)), .text(imported.id.uuidString)])
        await #expect(throws: LibraryError.self) { try await reopened.roadNetworkExtent(dataset: retained) }
        await #expect(throws: LibraryError.self) { try await reopened.prepareNetworkExtent(datasetID: imported.id) }
    }
}
