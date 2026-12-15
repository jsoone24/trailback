import Foundation
import Testing
@testable import JourneyCore

struct RecallRouteStagePreviewTests {
    func setup(_ fixture: ArchiveFixture, offsetTransfer: Bool = false) async throws -> (LibrarySession, TripWorkspace, MovementCandidate, NetworkDataset, [TrackObservation]) {
        let start = ISO8601DateFormatter().date(from: "2026-06-14T00:00:00Z")!
        let coordinates = [(0.0,0.0),(0.0,0.0005),(0.0,0.001),(0.0005,0.001),(0.001,0.001)]
        let formatter = ISO8601DateFormatter()
        let track = coordinates.enumerated().map { index, pair in
            "<trkpt lat='\(pair.0)' lon='\(pair.1)'><time>\(formatter.string(from:start.addingTimeInterval(Double(index)*60)))</time><hdop>1</hdop></trkpt>"
        }.joined()
        let raw = Data(("<gpx><trk><trkseg>"+track+"</trkseg></trk></gpx>").utf8)
        let gpx = fixture.root.appendingPathComponent("Generated-transfer.gpx");try raw.write(to:gpx)
        let library = try LibrarySession.create(at:fixture.library,title:"Generated mixed-mode transfer")
        let source = try await library.importEvidence(at:gpx)
        let trip = try await library.saveTrip(title:"차량에서 내려 도보",start:start,end:start.addingTimeInterval(600),
            timeZoneID:"UTC",photoIDs:[],evidenceSourceIDs:[source.id])
        _ = try await library.analyzeTrip(tripID:trip.trip.id)
        let workspace = try await library.tripWorkspace(tripID:trip.trip.id)
        let movement = try #require(workspace.analysis?.movements.first { $0.pointIDs.count == 5 })
        let points = workspace.observations.sorted { $0.timestamp < $1.timestamp }
        let nodes = coordinates.enumerated().map { index,pair in "<node id='\(index+1)' lat='\(pair.0)' lon='\(pair.1)'/>" }.joined()
        let extra = offsetTransfer ? "<node id='6' lat='0' lon='0.0015'/><node id='7' lat='0.0002' lon='0.0008'/><node id='8' lat='0.0002' lon='0.0012'/>" : ""
        let roadEnd = offsetTransfer ? 6 : 3
        let walkingStart = offsetTransfer ? "<nd ref='7'/><nd ref='8'/>" : "<nd ref='3'/>"
        let xml = "<osm>"+nodes+extra+"<way id='10'><nd ref='1'/><nd ref='2'/><nd ref='\(roadEnd)'/><tag k='highway' v='residential'/><tag k='foot' v='no'/></way><way id='20'>"+walkingStart+"<nd ref='4'/><nd ref='5'/><tag k='highway' v='footway'/><tag k='motor_vehicle' v='no'/></way></osm>"
        let file=fixture.root.appendingPathComponent("Generated-transfer.osm");try Data(xml.utf8).write(to:file)
        let network = try await library.importNetwork(at:file,origin:.synthetic)
        return (library,workspace,movement,network,points)
    }

    @Test func differentModeSnapsExposeAnUnknownTransferEvenWhenVirtualNodeIDsCollide() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await setup(f,offsetTransfer:true)
        let preview=try await library.prepareRecallRouteStages(tripID:workspace.revision.trip.id,movementID:movement.id,
            datasetID:network.id,boundaries:[.init(endObservationID:points[2].id,mode:.road),.init(endObservationID:points[4].id,mode:.walking)],maximumSnapDistance:30)
        let tighter = try await library.prepareRecallRouteStages(tripID: workspace.revision.trip.id, movementID: movement.id,
            datasetID: network.id, boundaries: [.init(endObservationID: points[2].id, mode: .road),
                .init(endObservationID: points[4].id, mode: .walking)], maximumSnapDistance: 5)
        #expect(tighter.stages[1].proposal?.options.isEmpty == true)
        #expect(tighter.maximumSnapDistance == 5)
        #expect(preview.maximumSnapDistance == 30)
        #expect(try await library.routingSnapshot().proposals.isEmpty)
        let car=try #require(preview.stages[0].proposal?.options.first?.path)
        let walk=try #require(preview.stages[1].proposal?.options.first?.path)
        #expect(car.waypointNodeIDs.last == walk.waypointNodeIDs.first)
        #expect((car.waypointNodeIDs.last ?? 0) < 0)
        let from=try #require(car.geometry.last),to=try #require(walk.geometry.first)
        #expect(GeoMath.distance(from,to)>20)
        #expect(preview.warnings.contains { $0.contains("전환") && $0.contains("미확인") })
        let transfer=try #require(preview.transfers.first { $0.fromPathID == car.id && $0.toPathID == walk.id })
        #expect(transfer.boundaryObservationID == points[2].id && transfer.state == .unknownGap)
        #expect(transfer.distanceMeters.map { $0 > 20 && $0 < 25 } == true)
        #expect(transfer.fromCoordinate == from && transfer.toCoordinate == to)
    }

    @Test func explicitVehicleThenWalkPreviewFollowsEachNetworkWithoutPersistingDrafts() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await setup(f)
        // Neither one-mode path can represent the complete journey.
        for mode in [RoadMode.driving,.walking] {
            let whole=try await library.proposeRoadRoute(tripID:workspace.revision.trip.id,movementID:movement.id,
                datasetID:network.id,mode:mode,maximumSnapDistance:5)
            #expect(whole.options.isEmpty)
        }
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
        let trackBefore=try db.rows("SELECT payload FROM track_points ORDER BY rowid")
        let preview=try await library.prepareRecallRouteStages(tripID:workspace.revision.trip.id,movementID:movement.id,
            datasetID:network.id,boundaries:[.init(endObservationID:points[2].id,mode:.road),.init(endObservationID:points[4].id,mode:.walking)],maximumSnapDistance:5)
        #expect(preview.stages.map(\.stage.mode)==[.road,.walking])
        let car=try #require(preview.stages[0].proposal),walk=try #require(preview.stages[1].proposal)
        #expect(car.mode == .driving && walk.mode == .walking)
        let carPath=try #require(car.options.first?.path),walkPath=try #require(walk.options.first?.path)
        #expect(Set(carPath.wayIDs)==[10] && Set(walkPath.wayIDs)==[20])
        #expect(carPath.feasibleUnderProfile == true && walkPath.feasibleUnderProfile == true)
        #expect(car.points.map(\.id)==points[0...2].map(\.id) && walk.points.map(\.id)==points[2...4].map(\.id))
        #expect(carPath.geometry.last == walkPath.geometry.first)
        let transfer=try #require(preview.transfers.first { $0.fromPathID == carPath.id && $0.toPathID == walkPath.id })
        #expect(transfer.state == .sharedNetworkPosition && transfer.distanceMeters == 0)
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
        #expect(try db.rows("SELECT payload FROM track_points ORDER BY rowid")==trackBefore)
    }

    @Test func railAndFlightStagesCannotQuietlyUseARoadFallback() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await setup(f)
        for mode in [TravelMode.rail,.flight,.ferry,.unknown] {
            let preview=try await library.prepareRecallRouteStages(tripID:workspace.revision.trip.id,movementID:movement.id,
                datasetID:network.id,boundaries:[.init(endObservationID:points[2].id,mode:mode),.init(endObservationID:points[4].id,mode:.walking)],maximumSnapDistance:5)
            #expect(preview.stages[0].proposal == nil && preview.stages[0].unknownReason?.isEmpty == false)
            #expect(preview.stages[0].stage.mode == mode)
            if [.rail, .ferry].contains(mode) {
                #expect(preview.stages[0].unknownReason?.contains("사용할 수 있는 선로·항로가 없습니다") == true)
                #expect(preview.stages[0].sourceDataset?.id == network.id)
            }
            #expect(preview.stages[1].proposal?.mode == .walking)
        }
        #expect(try await library.routingSnapshot().proposals.isEmpty)
    }

    @Test func changedOrCorruptSourcesCannotPreparePreciseStages() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await setup(f)
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(Data("damaged generated GPX".utf8)),.text(points[0].sourceID.uuidString)])
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
        await #expect(throws:(any Error).self) {
            try await library.prepareRecallRouteStages(tripID:workspace.revision.trip.id,movementID:movement.id,
                datasetID:network.id,boundaries:[.init(endObservationID:points[2].id,mode:.road),.init(endObservationID:points[4].id,mode:.walking)],maximumSnapDistance:5)
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
    }
}
