import Foundation
import Testing
@testable import JourneyCore

struct PedestrianRoadMatchTests {
    @Test(arguments: [0.000045, 0.00045])
    func walkingPrefersMappedPedestrianGeometryOnlyWithCloseAnchors(latitude: Double) async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(f,"a.jpg")
        _ = try helper.photo(f,"b.jpg",time:"2026:06:14 00:05:00",coordinate:(0,0.002))
        let (session, trip) = try await helper.trip(f)
        let id = trip.trip.id
        let analysis = try await session.analyzeTrip(tripID: id, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let xml = """
        <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="0.001"/><node id="3" lat="0" lon="0.002"/>
        <node id="4" lat="\(latitude)" lon="0"/><node id="5" lat="\(latitude)" lon="0.001"/><node id="6" lat="\(latitude)" lon="0.002"/>
        <way id="10"><nd ref="1"/><nd ref="2"/><nd ref="3"/><tag k="highway" v="primary"/><tag k="junction" v="circular"/><tag k="oneway" v="yes"/></way>
        <way id="20"><nd ref="4"/><nd ref="5"/><nd ref="6"/><tag k="highway" v="footway"/><tag k="footway" v="sidewalk"/></way></osm>
        """
        let url = f.root.appendingPathComponent("streets.osm")
        try Data(xml.utf8).write(to: url)
        let source = try await session.importNetwork(at:url,origin:.synthetic)
        let road = try await session.proposeRoadRoute(tripID:id,movementID:movement.id,datasetID:source.id,mode:.walking)
        let primary = try #require(road.options.first)
        let nearby = latitude < 0.0001
        #expect(primary.pedestrianMatch == (nearby ? .mappedWalkway : .unresolvedRing))
        #expect(Set(primary.path.wayIDs) == [nearby ? 20 : 10])
        if !nearby {
            let conflict = try #require(primary.walkwayAnchorConflict)
            #expect((0..<2).contains(conflict.index) && conflict.alternativeMeters > conflict.baselineMeters + 10)
        }
        #expect(primary.snaps.count == 2 && primary.snaps.allSatisfy { $0.distanceMeters <= 10 })
        let driving = try await session.proposeRoadRoute(tripID:id,movementID:movement.id,datasetID:source.id,mode:.driving)
        #expect(driving.options.first?.pedestrianMatch == nil && driving.options.first?.path.wayIDs.contains(10) == true)
    }

    @Test(arguments: [false, true])
    func comparisonGeometryCannotBecomeASelectableRoute(timeConflict: Bool) async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(f,"start.jpg")
        _ = try helper.photo(f,"end.jpg",time:"2026:06:14 00:05:00",coordinate:(0,0.008))
        let (session, trip) = try await helper.trip(f)
        let id = trip.trip.id
        let analysis = try await session.analyzeTrip(tripID:id,includePhotoGPS:true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        // Both alternatives have accurate endpoints. The short footway is at the
        // far end, not at the middle of the ambiguous arc. The bowed road is too slow.
        let xml = """
        <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="0.004"/><node id="3" lat="0" lon="0.008"/>
        <node id="4" lat="0.00004" lon="0"/><node id="5" lat="\(timeConflict ? 0.005 : 0.00004)" lon="0.004"/>
        <node id="6" lat="0.00004" lon="0.007"/><node id="7" lat="0.00004" lon="0.008"/>
        <way id="10"><nd ref="1"/><nd ref="2"/><nd ref="3"/><tag k="highway" v="primary"/><tag k="junction" v="circular"/></way>
        <way id="20"><nd ref="4"/><nd ref="5"/><nd ref="6"/><tag k="highway" v="residential"/></way>
        <way id="21"><nd ref="6"/><nd ref="7"/><tag k="highway" v="footway"/></way></osm>
        """
        let url = f.root.appendingPathComponent("comparison.osm")
        try Data(xml.utf8).write(to:url)
        let source = try await session.importNetwork(at:url,origin:.synthetic)
        let result = try await session.proposeRoadRoute(tripID:id,movementID:movement.id,datasetID:source.id,mode:.walking)
        let reference = try #require(result.options.first)
        let report = try #require(reference.walkwayComparison)
        #expect(reference.pedestrianMatch == .unresolvedRing && Set(reference.path.wayIDs) == [10])
        #expect(!report.geometry.isEmpty && report.geometry != reference.path.geometry)
        switch report.reason {
        case .pedestrianEdgeTooFar(let meters): #expect(!timeConflict && meters > 300)
        case .insufficientTime(let leg, let needed, let recorded): #expect(timeConflict && leg == 0 && needed > recorded && recorded == 300)
        default: Issue.record("Unexpected reason")
        }
        let reopened = try LibrarySession.open(at:f.library)
        let layer = try #require(try await reopened.recallMapSnapshot(tripID:id,includeRoadCandidates:true).map.layers.first { $0.roadProposalID == result.id })
        #expect(layer.roadTiming?.walkwayComparison == report && layer.geometry == reference.path.geometry)
    }

    @Test func hidingTwoRingEdgesDoesNotBridgeTheRemainingWalkingSegments() throws {
        let points = try (0..<8).map { try GeoCoordinate(latitude: 0, longitude: Double($0) / 1000) }
        let ids: [Int64] = [1, 1, 2, 2, 3, 2, 4]
        #expect(PedestrianRoadProfile.mapParts(geometry: points, wayIDs: ids, rings: [2]) ==
            [Array(points[0...2]), Array(points[4...5]), Array(points[6...7])])
        #expect(PedestrianRoadProfile.mapParts(geometry: points, wayIDs: ids, rings: [5]) == nil)
        #expect(PedestrianRoadProfile.mapParts(geometry: [], wayIDs: ids, rings: [2]) == [])
    }

    @Test func neverTreatsTaggedSidewalkOrSeparateFootwayAsAnUnverifiedCarriageway() {
        let ring = ["junction":"roundabout","highway":"secondary"]
        #expect(PedestrianRoadProfile.uncertainRing(ring))
        for tag in [["sidewalk:left":"yes"],["sidewalk":"both"],["foot":"designated"],["highway":"footway"]] {
            #expect(!PedestrianRoadProfile.uncertainRing(ring.merging(tag) { _, new in new }))
        }
        #expect(PedestrianRoadProfile.uncertainRing(ring.merging(["sidewalk":"separate"]) { _,new in new }))
    }
}
