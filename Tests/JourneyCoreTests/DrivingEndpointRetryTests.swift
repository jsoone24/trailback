import Foundation
import Testing
@testable import JourneyCore

struct DrivingEndpointRetryTests {
    @Test func adjacentCarriagewayCanConnectWithoutChangingRadiusOrIgnoringAccess() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(f, "Start.jpg")
        _ = try helper.photo(f, "End.jpg", time: "2026:06:14 00:02:00", coordinate: (0, 0.002))
        let (library, trip) = try await helper.trip(f)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let xml = """
        <osm><node id='1' lat='.00018' lon='-.0005'/><node id='2' lat='0' lon='-.0001'/>
        <node id='3' lat='0' lon='0'/><node id='4' lat='0' lon='.0001'/><node id='5' lat='0' lon='.0002'/>
        <node id='6' lat='.00018' lon='.001'/><node id='7' lat='0' lon='.002'/>
        <way id='20'><nd ref='1'/><nd ref='2'/><nd ref='3'/><nd ref='4'/><nd ref='5'/><tag k='highway' v='service'/><tag k='oneway' v='yes'/></way>
        <way id='21'><nd ref='1'/><nd ref='6'/><nd ref='7'/><tag k='highway' v='residential'/><tag k='oneway' v='yes'/></way></osm>
        """
        func source(_ name: String, _ bytes: String) async throws -> NetworkDataset {
            let url = f.root.appendingPathComponent(name)
            try Data(bytes.utf8).write(to: url)
            return try await library.importNetwork(at: url, origin: .synthetic)
        }
        let roads = try await source("Streets.osm", xml)
        func trial(_ id: UUID, _ radius: Double) async throws -> RoadRouteProposal {
            try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: movement.id, datasetID: id,
                mode: .driving, maximumSnapDistance: radius)
        }
        let narrow = try await trial(roads.id, 14)
        #expect(narrow.options.isEmpty)
        let broad = try await trial(roads.id, 35)
        let option = try #require(broad.options.first { $0.path.feasibleUnderProfile == true })
        #expect(option.snaps.count == 2 && option.snaps.allSatisfy { $0.distanceMeters <= 35 })
        #expect(option.snaps.first!.distanceMeters > 14 && Set(option.path.wayIDs) == [21])
        #expect(option.path.geometry.count >= 3 && option.path.distanceMeters > 200)
        #expect(try await trial(roads.id, 35).id == broad.id)
        let closed = try await source("Closed.osm", xml.replacingOccurrences(of: "<tag k='highway' v='residential'/>",
            with: "<tag k='highway' v='residential'/><tag k='motor_vehicle' v='no'/>"))
        #expect(try await trial(closed.id, 35).options.isEmpty)
    }
}
