import Foundation
import Testing
@testable import JourneyCore

/// Routes the owner draws on the day map between two photos: each leg found along a stored road area
/// on this Mac (or kept as a faint link where none joins), saved as appended revisions, and drawn over
/// the automatic lines of its time on every map. Synthetic grids and photos only.
struct RecallOwnerRouteTests {
    // MARK: Leg router

    /// A 3 × 3 grid of streets 0.001° apart; its top row runs one way, west to east.
    static func gridXML(oneWayTop: Bool = true) -> String {
        var nodes = ""
        for row in 0..<3 { for column in 0..<3 { nodes += "<node id='\(row * 10 + column + 1)' lat='\(Double(row) * 0.001)' lon='\(Double(column) * 0.001)'/>" } }
        var ways = ""
        for row in 0..<3 {
            let refs = (0..<3).map { "<nd ref='\(row * 10 + $0 + 1)'/>" }.joined()
            let oneway = row == 2 && oneWayTop ? "<tag k='oneway' v='yes'/>" : ""
            ways += "<way id='\(100 + row)'>\(refs)<tag k='highway' v='residential'/>\(oneway)</way>"
        }
        for column in 0..<3 {
            let refs = (0..<3).map { "<nd ref='\($0 * 10 + column + 1)'/>" }.joined()
            ways += "<way id='\(200 + column)'>\(refs)<tag k='highway' v='residential'/></way>"
        }
        return "<osm>" + nodes + ways + "</osm>"
    }
    final class Reads: @unchecked Sendable {
        private let lock = NSLock(); private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }
    func area(_ data: Data, id: UUID = UUID(), extent: NetworkCoverageExtent? = nil, transport: Bool = false) throws -> OwnerRouteArea {
        let network = try OSMNetworkParser.parse(data)
        return OwnerRouteArea(id: id, digest: "digest-\(id)", extent: try extent ?? NetworkCoverageExtent(network: network),
            nodeCount: network.nodes.count, includesTransportWays: transport, attribution: "© OpenStreetMap contributors", licenseURL: nil)
    }
    func router(_ areas: [(OwnerRouteArea, Data)], reads: Reads = Reads()) -> OwnerRouteLegRouter {
        let bytes = Dictionary(uniqueKeysWithValues: areas.map { ($0.0.id, $0.1) })
        return OwnerRouteLegRouter(areas: areas.map(\.0)) { id in
            reads.add()
            guard let data = bytes[id] else { throw LibraryError.temporal("없는 자료") }
            return data
        }
    }
    func point(_ latitude: Double, _ longitude: Double) throws -> GeoCoordinate { try GeoCoordinate(latitude: latitude, longitude: longitude) }
    func length(_ points: [GeoCoordinate]) -> Double { zip(points, points.dropFirst()).reduce(0) { $0 + GeoMath.distance($1.0, $1.1) } }

    @Test func aLegRunsFromClickToClickAlongTheStreets() async throws {
        let data = Data(Self.gridXML().utf8)
        let network = try OSMNetworkParser.parse(data)
        let router = router([(try area(data), data)])
        // A few metres off the corners, as a click lands.
        let from = try point(0.00003, 0.00002), to = try point(0.00197, 0.00198)
        let leg = try await router.leg(from: from, to: to, mode: .walking)
        #expect(leg.basis == .roads && leg.mode == .walking && leg.datasetID != nil)
        #expect(leg.geometry.first == from && leg.geometry.last == to)
        // Every point between the clicks lies on a street of the grid.
        func onStreet(_ value: Double) -> Bool { abs(value * 1000 - (value * 1000).rounded()) < 0.01 }
        #expect(network.nodes.count == 9)
        #expect(leg.geometry.dropFirst().dropLast().allSatisfy { onStreet($0.latitude) || onStreet($0.longitude) })
        #expect(leg.geometry.count >= 4)
        #expect(length(leg.geometry) >= GeoMath.distance(from, to))
    }

    @Test func drivingKeepsToTheOneWayStreetAndWalkingDoesNot() async throws {
        let data = Data(Self.gridXML().utf8)
        let router = router([(try area(data), data)])
        // Along the top row against its one-way direction: east to west.
        let from = try point(0.002, 0.002), to = try point(0.002, 0)
        let walk = try await router.leg(from: from, to: to, mode: .walking)
        let drive = try await router.leg(from: from, to: to, mode: .road)
        #expect(walk.basis == .roads && drive.basis == .roads)
        #expect(length(walk.geometry) < 250)
        #expect(length(drive.geometry) > length(walk.geometry) + 150)
        #expect(drive.geometry.contains { $0.latitude < 0.0015 })
    }

    @Test func aClickFarFromAnyStreetOrAreaIsAFaintLink() async throws {
        let data = Data(Self.gridXML().utf8)
        // The area reaches well past its streets: an end 2.5 km from them is inside it, but no street joins it.
        let wide = try NetworkCoverageExtent(coordinates: [point(-0.05, -0.05), point(0.05, 0.05)])
        let router = router([(try area(data, extent: wide), data)])
        let from = try point(0.001, 0.001), far = try point(0.001, 0.0245)
        let leg = try await router.leg(from: from, to: far, mode: .walking)
        #expect(leg.basis == .unrouted && leg.geometry == [from, far] && leg.mode == .walking)
        // No stored area holds both ends at all.
        let outside = try await router.leg(from: from, to: try point(0.2, 0.2), mode: .road)
        #expect(outside.basis == .unrouted && outside.geometry.count == 2)
    }

    @Test func anEndFartherThan500MetresFromAnyRoadIsJoinedToTheNearestOneAndLeftOff() async throws {
        let data = Data(Self.gridXML().utf8)
        let wide = try NetworkCoverageExtent(coordinates: [point(-0.05, -0.05), point(0.05, 0.05)])
        let router = router([(try area(data, extent: wide), data)])
        // A photo inside a large site, about 800 m east of the grid's east street.
        let from = try point(0.001, 0.0001), site = try point(0.001, 0.0092)
        #expect(GeoMath.distance(site, try point(0.001, 0.002)) > OwnerRouteLegRouter.farReach)
        for mode in [TravelMode.walking, .road] {
            let leg = try await router.leg(from: from, to: site, mode: mode)
            // The line follows the streets and ends where it meets the east street, not out at the photo:
            // the drawing joins the photo to it with a piece of its own, drawn as an unknown link.
            #expect(leg.basis == .roads && leg.geometry.first == from)
            #expect(leg.geometry.allSatisfy { $0.longitude <= 0.00201 })
            #expect(leg.geometry.last.map { abs($0.longitude - 0.002) < 0.00001 } == true)
        }
    }

    /// A street along latitude 0 from longitude 0 to 0.04 (about 4.5 km) kept as two areas that meet at
    /// longitude 0.02, as two streets areas along a long leg are: each holds one end only.
    static func twoAreasXML() -> (west: String, east: String) {
        func street(_ ids: ClosedRange<Int>, way: Int, side: (node: Int, lat: Double, lon: Double, joins: Int)) -> String {
            var xml = "<osm>"
            for id in ids { xml += "<node id='\(id)' lat='0' lon='\(Double(id - 1) * 0.001)'/>" }
            xml += "<node id='\(side.node)' lat='\(side.lat)' lon='\(side.lon)'/>"
            xml += "<way id='\(way)'>" + ids.map { "<nd ref='\($0)'/>" }.joined() + "<tag k='highway' v='residential'/></way>"
            xml += "<way id='\(way + 10)'><nd ref='\(side.joins)'/><nd ref='\(side.node)'/><tag k='highway' v='residential'/></way>"
            return xml + "</osm>"
        }
        return (street(1...21, way: 1, side: (100, 0.001, 0, 1)), street(21...41, way: 2, side: (200, 0.001, 0.04, 41)))
    }

    @Test func aLegLongerThanOneStreetsAreaFollowsTheStreetsAcrossBoth() async throws {
        let xml = Self.twoAreasXML()
        let west = Data(xml.west.utf8), east = Data(xml.east.utf8)
        let westArea = try area(west), eastArea = try area(east)
        let router = router([(westArea, west), (eastArea, east)])
        let from = try point(0.001, 0.00002), to = try point(0.001, 0.03998)
        // Neither area holds both ends.
        #expect(router.candidates(from: from, to: to, mode: .walking).isEmpty)
        for mode in [TravelMode.walking, .road] {
            let leg = try await router.leg(from: from, to: to, mode: mode)
            #expect(leg.basis == .roads && leg.mode == mode)
            #expect(leg.geometry.first == from && leg.geometry.last == to)
            // Along the street through the point where the two areas meet, never straight across.
            #expect(leg.geometry.contains { abs($0.longitude - 0.02) < 0.000001 && $0.latitude == 0 })
            #expect(leg.geometry.dropFirst().dropLast().allSatisfy { abs($0.latitude) < 0.000001 || abs($0.longitude) < 0.000001 || abs($0.longitude - 0.04) < 0.000001 })
            // Kept under the area holding its start.
            #expect(leg.datasetID == westArea.id && leg.datasetDigest == westArea.digest)
        }
    }

    @Test func aWalkOnlyAMotorwayJoinsFollowsItRatherThanAFaintLink() async throws {
        // Two streets either side of a motorway bridge, and an avenue tagged closed to people on foot.
        var nodes = ""
        for id in 1...9 { nodes += "<node id='\(id)' lat='0' lon='\(Double(id - 1) * 0.001)'/>" }
        let xml = "<osm>" + nodes
            + "<way id='1'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way>"
            + "<way id='2'><nd ref='3'/><nd ref='4'/><nd ref='5'/><tag k='highway' v='motorway'/></way>"
            + "<way id='3'><nd ref='5'/><nd ref='6'/><nd ref='7'/><tag k='highway' v='secondary'/><tag k='foot' v='no'/></way>"
            + "<way id='4'><nd ref='7'/><nd ref='8'/><nd ref='9'/><tag k='highway' v='residential'/></way></osm>"
        let data = Data(xml.utf8)
        let router = router([(try area(data), data)])
        let from = try point(0.00002, 0.0005), to = try point(0.00002, 0.0075)
        let leg = try await router.leg(from: from, to: to, mode: .walking)
        #expect(leg.basis == .roads && leg.mode == .walking && leg.geometry.first == from && leg.geometry.last == to)
        #expect(leg.geometry.contains { abs($0.longitude - 0.003) < 0.000001 } && leg.geometry.contains { abs($0.longitude - 0.005) < 0.000001 })
        // A walk along streets open to it is found as before.
        let short = try await router.leg(from: from, to: try point(0.00002, 0.0015), mode: .walking)
        #expect(short.basis == .roads && !short.geometry.contains { $0.longitude > 0.0021 })
    }

    @Test func anEndBesidePathsCutOffFromTheRoadsIsJoinedToTheRoadBeyondThem() async throws {
        // A loop of footways around a building, joined to nothing, and a street 300 m north of it.
        var xml = "<osm>"
        for id in 1...5 { xml += "<node id='\(id)' lat='0.003' lon='\(Double(id - 1) * 0.002)'/>" }
        xml += "<node id='11' lat='0' lon='0'/><node id='12' lat='0' lon='0.0004'/><node id='13' lat='0.0004' lon='0.0004'/><node id='14' lat='0.0004' lon='0'/>"
        xml += "<way id='1'><nd ref='1'/><nd ref='2'/><nd ref='3'/><nd ref='4'/><nd ref='5'/><tag k='highway' v='residential'/></way>"
        xml += "<way id='2'><nd ref='11'/><nd ref='12'/><nd ref='13'/><nd ref='14'/><nd ref='11'/><tag k='highway' v='footway'/></way></osm>"
        let data = Data(xml.utf8)
        let router = router([(try area(data), data)])
        let photo = try point(0.0002, 0.0002), along = try point(0.003, 0.008)
        let leg = try await router.leg(from: photo, to: along, mode: .walking)
        // The line starts on the street, about 300 m from the photo; the footways lead nowhere.
        #expect(leg.basis == .roads && leg.geometry.last == along)
        #expect(leg.geometry.first.map { abs($0.latitude - 0.003) < 0.000001 } == true)
    }

    @Test func aClickInTheWaterBesideTheStreetsJoinsTheNearestOne() async throws {
        let data = Data(Self.gridXML().utf8)
        let wide = try NetworkCoverageExtent(coordinates: [point(-0.02, -0.02), point(0.02, 0.02)])
        let router = router([(try area(data, extent: wide), data)])
        // About 390 m east of the grid's east street: past the usual reach, within the far one.
        let from = try point(0, 0), water = try point(0.001, 0.0055)
        let leg = try await router.leg(from: from, to: water, mode: .walking)
        // The way runs along the streets and ends where it meets the east street, not out on the water.
        #expect(leg.basis == .roads && leg.geometry.first == from)
        #expect(leg.geometry.allSatisfy { $0.longitude <= 0.00201 })
        #expect(leg.geometry.last.map { abs($0.longitude - 0.002) < 0.00001 && abs($0.latitude - 0.001) < 0.00001 } == true)
    }

    @Test func theMostDetailedAreaHoldingBothEndsIsTried() async throws {
        let data = Data(Self.gridXML().utf8)
        let detailed = try area(data)
        let coarse = try area(data, extent: try NetworkCoverageExtent(coordinates: [point(-0.05, -0.05), point(0.05, 0.05)]))
        let mainRoads = try area(data, transport: true)
        let router = router([(coarse, data), (detailed, data), (mainRoads, data)])
        let from = try point(0, 0), to = try point(0.002, 0.002)
        #expect(router.candidates(from: from, to: to, mode: .walking).map(\.id) == [detailed.id, coarse.id, mainRoads.id])
        // Driving takes a main-roads area as readily as a streets one.
        #expect(router.candidates(from: from, to: to, mode: .driving).first?.id != coarse.id)
        let leg = try await router.leg(from: from, to: to, mode: .walking)
        #expect(leg.datasetID == detailed.id && leg.datasetDigest == detailed.digest)
    }

    @Test func aStraightLegNeverReadsAnArea() async throws {
        let data = Data(Self.gridXML().utf8), reads = Reads()
        let router = router([(try area(data), data)], reads: reads)
        let from = try point(0, 0), to = try point(0.002, 0.002)
        let leg = try await router.leg(from: from, to: to, mode: .unknown)
        #expect(leg.basis == .straight && leg.geometry == [from, to] && reads.value == 0)
        // Areas are read once, whatever the number of legs.
        _ = try await router.leg(from: from, to: to, mode: .walking)
        _ = try await router.leg(from: to, to: from, mode: .road)
        #expect(reads.value == 1)
        #expect(await router.parseCount == 1)
    }

    @Test func aCancelledLegThrowsAndKeepsNothing() async throws {
        let data = Data(Self.gridXML().utf8)
        let router = router([(try area(data), data)])
        let task = Task { try await router.leg(from: try point(0, 0), to: try point(0.002, 0.002), mode: .walking) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    // MARK: Coverage

    @Test func aRouteCoversWhatLiesInsideOrMostlyInsideItsTime() {
        let start = Date(timeIntervalSince1970: 1_781_400_000)
        let span = [DateInterval(start: start, end: start.addingTimeInterval(600))]
        func covers(_ a: Double, _ b: Double) -> Bool {
            RecallOwnerRouteCoverage.covers(start: start.addingTimeInterval(a), end: start.addingTimeInterval(b), spans: span)
        }
        #expect(covers(0, 600))
        #expect(covers(-1, 601))
        #expect(!covers(-2, 1))
        #expect(covers(-100, 300))
        #expect(!covers(-400, 200))
        #expect(covers(300, 300))
        #expect(!covers(700, 700))
        #expect(!covers(300, 200))
    }

    // MARK: Library

    /// Four photos five minutes apart along a street, a stored area of streets around them, a ferry area
    /// that must never be routed in, and the trip's route worked out.
    struct Library {
        let session: LibrarySession
        let tripID: UUID
        let photos: [TripPhotoMoment]
        let area: OwnerRouteArea
        let fixture: ArchiveFixture
    }
    func library(otherDay: Bool = false) async throws -> Library {
        let f = try ArchiveFixture()
        for (index, minute) in [0, 5, 10, 15].enumerated() {
            _ = try f.photo("p\(index).jpg", wallTime: String(format: "2026:06:14 10:%02d:00", minute), longitudeEast: 1 + Double(index) * 0.001)
        }
        if otherDay { _ = try f.photo("next.jpg", wallTime: "2026:06:15 10:00:00", longitudeEast: 1.004) }
        let session = try LibrarySession.create(at: f.library, title: "Drawn routes")
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let records = try await session.snapshot().photos
        let trip = try await session.saveTrip(title: "Travel", start: Date(timeIntervalSince1970: 1_781_308_800),
            end: Date(timeIntervalSince1970: 1_781_568_000), timeZoneID: "UTC", photoIDs: records.map(\.id), evidenceSourceIDs: [])
        _ = try await session.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections)
        // Two parallel streets along the photos, joined at both ends.
        var nodes = "", near = "", far = ""
        for index in 0..<7 {
            let longitude = 0.999 + Double(index) * 0.001
            nodes += "<node id='\(index + 1)' lat='-33.5' lon='\(longitude)'/><node id='\(index + 101)' lat='-33.501' lon='\(longitude)'/>"
            near += "<nd ref='\(index + 1)'/>"; far += "<nd ref='\(index + 101)'/>"
        }
        let xml = "<osm>\(nodes)<way id='1'>\(near)<tag k='highway' v='residential'/></way><way id='2'>\(far)<tag k='highway' v='residential'/></way>"
            + "<way id='3'><nd ref='1'/><nd ref='101'/><tag k='highway' v='residential'/></way><way id='4'><nd ref='7'/><nd ref='107'/><tag k='highway' v='residential'/></way></osm>"
        let file = f.root.appendingPathComponent("streets.osm"); try Data(xml.utf8).write(to: file)
        _ = try await session.importNetwork(at: file, origin: .synthetic)
        let ferry = f.root.appendingPathComponent("\(LibrarySession.autoFerriesTitle) · synthetic.osm")
        try Data(xml.replacingOccurrences(of: "residential", with: "service").utf8).write(to: ferry)
        _ = try await session.importNetwork(at: ferry, origin: .synthetic)
        let workspace = try await session.tripWorkspace(tripID: trip.trip.id)
        let photos = workspace.photos.filter { $0.time != nil }.sorted { $0.time! < $1.time! }
        let areas = try await session.ownerRouteAreas()
        return Library(session: session, tripID: trip.trip.id, photos: photos, area: try #require(areas.first), fixture: f)
    }
    func coordinate(_ photo: TripPhotoMoment) throws -> GeoCoordinate { try #require(photo.coordinate) }
    /// A roads leg in the library's area, a bend through the far street.
    func roadsLeg(_ from: GeoCoordinate, _ to: GeoCoordinate, in area: OwnerRouteArea) throws -> RecallOwnerRoute.Leg {
        .init(mode: .walking, basis: .roads, geometry: [from, try point(-33.501, from.longitude), try point(-33.501, to.longitude), to],
              datasetID: area.id, datasetDigest: area.digest)
    }

    @Test func theFerryAreaIsNeverOfferedForALeg() async throws {
        let l = try await library(); defer { l.fixture.clean() }
        let areas = try await l.session.ownerRouteAreas()
        let titles = try await l.session.networkDatasets().map(\.title)
        #expect(titles.count == 2 && areas.count == 1)
        #expect(areas.first?.includesTransportWays == false)
    }

    @Test func savingEditingRetractingAndRestoringOnlyAppend() async throws {
        let l = try await library(); defer { l.fixture.clean() }
        let s = l.session, photos = l.photos
        let a = try coordinate(photos[0]), d = try coordinate(photos[3])
        let workspace = try await s.tripWorkspace(tripID: l.tripID)
        let saved = try await s.saveRecallOwnerRoute(tripID: l.tripID, startPhotoID: photos[0].photoID, endPhotoID: photos[3].photoID,
            waypoints: [a, d], legs: [try roadsLeg(a, d, in: l.area)])
        var active = try await s.activeRecallOwnerRoutes(workspace: workspace)
        #expect(active.count == 1 && active[0].interval == DateInterval(start: photos[0].time!, end: photos[3].time!))
        // Edited: a point in between, the second leg straight. The chain's newest revision is drawn.
        let via = try point(-33.5005, 1.0015)
        let edited = try await s.saveRecallOwnerRoute(tripID: l.tripID, startPhotoID: photos[0].photoID, endPhotoID: photos[3].photoID,
            waypoints: [a, via, d], legs: [.unrouted(a, via, mode: .walking), .straight(via, d)], editing: saved.routeID)
        #expect(edited.routeID == saved.routeID && edited.supersedesID == saved.id)
        active = try await s.activeRecallOwnerRoutes(workspace: workspace)
        #expect(active.map(\.route.id) == [edited.id])
        _ = try await s.retractRecallOwnerRoute(routeID: saved.routeID)
        #expect(try await s.activeRecallOwnerRoutes(workspace: workspace).isEmpty)
        _ = try await s.restoreRecallOwnerRoute(revisionID: edited.id)
        active = try await s.activeRecallOwnerRoutes(workspace: workspace)
        #expect(active.count == 1 && active[0].route.waypoints == [a, via, d] && active[0].route.legs == edited.legs)
        let history = try await s.recallOwnerRouteHistory(tripID: l.tripID)
        #expect(history.count == 4 && history.map(\.id).contains(saved.id) && history.filter(\.isRetracted).count == 1)
        // A newer route over part of that time retracts the older one, by appending.
        let b = try coordinate(photos[1]), c = try coordinate(photos[2])
        let newer = try await s.saveRecallOwnerRoute(tripID: l.tripID, startPhotoID: photos[1].photoID, endPhotoID: photos[2].photoID,
            waypoints: [b, c], legs: [.straight(b, c)])
        active = try await s.activeRecallOwnerRoutes(workspace: workspace)
        #expect(active.map(\.route.id) == [newer.id])
        #expect(try await s.recallOwnerRouteHistory(tripID: l.tripID).count == 6)
    }

    /// A route saved, handed back and drawn again while a photo taken out is still being worked out: it is
    /// keyed by its photos, not by the analysis, so each step lands on the stale analysis, a step run twice
    /// changes nothing, and the analysis worked out afterwards draws the route.
    @Test func aRouteChangedWhileAPhotoTakenOutIsWorkedOutLandsAndStays() async throws {
        let l = try await library(); defer { l.fixture.clean() }
        let s = l.session, photos = l.photos
        let trip = try await s.tripWorkspace(tripID: l.tripID).revision.trip
        _ = try await s.saveTrip(id: trip.id, title: trip.title, start: trip.start, end: trip.end, timeZoneID: trip.timeZoneID,
            photoIDs: trip.photoIDs.filter { $0 != photos[1].photoID }, evidenceSourceIDs: [])
        #expect(try await s.tripWorkspace(tripID: l.tripID).isAnalysisStale)
        let a = try coordinate(photos[0]), d = try coordinate(photos[3])
        let saved = try await s.saveRecallOwnerRoute(tripID: l.tripID, startPhotoID: photos[0].photoID, endPhotoID: photos[3].photoID,
            waypoints: [a, d], legs: [.straight(a, d)])
        _ = try await s.retractRecallOwnerRoute(routeID: saved.routeID)
        _ = try await s.retractRecallOwnerRoute(routeID: saved.routeID)
        _ = try await s.restoreRecallOwnerRoute(routeID: saved.routeID)
        _ = try await s.restoreRecallOwnerRoute(routeID: saved.routeID)
        #expect(try await s.recallOwnerRouteHistory(tripID: l.tripID).count == 3)
        _ = try await s.analyzeTrip(tripID: l.tripID, photoEvidence: .exifGPSAndCorrections, carryingUnchangedRoads: true)
        let fresh = try await s.tripWorkspace(tripID: l.tripID)
        #expect(!fresh.isAnalysisStale)
        let active = try await s.activeRecallOwnerRoutes(workspace: fresh)
        #expect(active.map(\.route.routeID) == [saved.routeID] && active.first?.route.waypoints == [a, d])
    }

    @Test func whatCannotBeSavedIsRefusedWithNothingWritten() async throws {
        let l = try await library(otherDay: true); defer { l.fixture.clean() }
        let s = l.session, photos = l.photos
        let a = try coordinate(photos[0]), d = try coordinate(photos[3])
        func save(start: Int = 0, end: Int = 3, waypoints: [GeoCoordinate], legs: [RecallOwnerRoute.Leg]) async throws {
            _ = try await s.saveRecallOwnerRoute(tripID: l.tripID, startPhotoID: photos[start].photoID, endPhotoID: photos[end].photoID,
                waypoints: waypoints, legs: legs)
        }
        // A leg that does not end at its point.
        await #expect(throws: LibraryError.self) { try await save(waypoints: [a, d], legs: [.straight(a, try self.point(-33.5, 1.01))]) }
        // Too many points.
        let many = (0..<203).map { try! self.point(-33.5, 1 + Double($0) * 0.00001) }
        await #expect(throws: LibraryError.self) {
            try await save(waypoints: many, legs: zip(many, many.dropFirst()).map { .straight($0.0, $0.1) })
        }
        // A point off the globe, as a damaged record could hold one.
        if let off = try? JSONDecoder().decode(GeoCoordinate.self, from: Data(#"{"latitude":95,"longitude":1}"#.utf8)) {
            await #expect(throws: LibraryError.self) { try await save(waypoints: [a, off], legs: [.straight(a, off)]) }
        }
        // The same photo at both ends.
        await #expect(throws: LibraryError.self) { try await save(end: 0, waypoints: [a, a], legs: [.straight(a, a)]) }
        // Photos of two days.
        let next = try coordinate(photos[4])
        await #expect(throws: LibraryError.self) { try await save(end: 4, waypoints: [a, next], legs: [.straight(a, next)]) }
        // A road found in an area whose contents changed since.
        var stale = try roadsLeg(a, d, in: l.area)
        stale = .init(mode: stale.mode, basis: .roads, geometry: stale.geometry, datasetID: l.area.id, datasetDigest: "changed")
        await #expect(throws: LibraryError.self) { try await save(waypoints: [a, d], legs: [stale]) }
        #expect(try await s.recallOwnerRouteHistory(tripID: l.tripID).isEmpty)
    }

    @Test func aRouteWhosePhotosChangedIsLeftOutQuietly() async throws {
        let l = try await library(); defer { l.fixture.clean() }
        let s = l.session, photos = l.photos
        let a = try coordinate(photos[0]), d = try coordinate(photos[3])
        let route = try await s.saveRecallOwnerRoute(tripID: l.tripID, startPhotoID: photos[0].photoID, endPhotoID: photos[3].photoID,
            waypoints: [a, d], legs: [.straight(a, d)])
        // Photos taken out of the trip, or whose clocks now put the end before the start.
        let removed = photos.filter { $0.photoID != photos[3].photoID }
        #expect(LibrarySession.activeOwnerRoutes([route], photos: removed).isEmpty)
        let swapped = photos.map { photo -> TripPhotoMoment in
            guard photo.photoID == photos[3].photoID else { return photo }
            return TripPhotoMoment(photoID: photo.photoID, time: photos[0].time!.addingTimeInterval(-60), coordinate: photo.coordinate,
                locationBasis: photo.locationBasis, clockRevisionID: photo.clockRevisionID, locationRevisionID: photo.locationRevisionID, manualAnchor: photo.manualAnchor)
        }
        #expect(LibrarySession.activeOwnerRoutes([route], photos: swapped).isEmpty)
        #expect(LibrarySession.activeOwnerRoutes([route], photos: photos).count == 1)
    }

    @Test func roadLegsAreThinnedButKeepTheirEnds() throws {
        let from = try point(0, 0), to = try point(0, 0.002)
        let line = [from] + (1..<20).map { try! point(0.0000001 * Double($0 % 2), 0.0001 * Double($0)) } + [to]
        let leg = RecallOwnerRoute.Leg(mode: .walking, basis: .roads, geometry: line, datasetID: UUID(), datasetDigest: "d")
        let thinned = RecallOwnerRoute.simplified([leg, .straight(from, to)])
        #expect(thinned[0].geometry.first == from && thinned[0].geometry.last == to && thinned[0].geometry.count < line.count)
        #expect(thinned[1] == .straight(from, to))
    }

    @Test func anOffRoadEndIsItsOwnUnknownPieceKeptThroughThinningAndSaving() async throws {
        let from = try point(0, 0), to = try point(0.01, 0.002)
        let road = [try point(0.003, 0)] + (1..<20).map { try! point(0.003 + 0.0000001 * Double($0 % 2), 0.0001 * Double($0)) } + [try point(0.003, 0.002)]
        let leg = RecallOwnerRoute.Leg(mode: .walking, basis: .roads, geometry: [from] + road + [to], datasetID: UUID(), datasetDigest: "d",
            offRoadStart: true, offRoadEnd: true)
        #expect(leg.pieces.map(\.onRoad) == [false, true, false])
        #expect(leg.pieces.first?.geometry == [from, road[0]] && leg.pieces.last?.geometry == [road[road.count - 1], to])
        let thinned = RecallOwnerRoute.simplified([leg])[0]
        #expect(thinned.offRoadStart == true && thinned.offRoadEnd == true && thinned.geometry.count < leg.geometry.count)
        #expect(Array(thinned.geometry.prefix(2)) == [from, road[0]] && Array(thinned.geometry.suffix(2)) == [road[road.count - 1], to])
        // A leg kept before these marks existed reads as all road; a straight leg never carries them.
        let plain = RecallOwnerRoute.Leg(mode: .walking, basis: .roads, geometry: [from] + road, datasetID: UUID(), datasetDigest: "d")
        let encoded = try JSONEncoder().encode(plain)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("offRoad"))
        #expect(try JSONDecoder().decode(RecallOwnerRoute.Leg.self, from: encoded).pieces.map(\.onRoad) == [true])
        #expect(RecallOwnerRoute.Leg(mode: .walking, basis: .unrouted, geometry: [from, to], offRoadStart: true).offRoadStart == nil)
        #expect(try JSONDecoder().decode(RecallOwnerRoute.Leg.self, from: JSONEncoder().encode(leg)) == leg)
    }

    @Test func aSavedRouteDrawsItsOffRoadEndAsAnUnknownLink() async throws {
        let l = try await library(); defer { l.fixture.clean() }
        let s = l.session, photos = l.photos
        let a = try coordinate(photos[0]), d = try coordinate(photos[3])
        // The start photo stands off the road: its leg meets the road a little south of it.
        let joined = try point(-33.501, a.longitude)
        let leg = RecallOwnerRoute.Leg(mode: .walking, basis: .roads, geometry: [a, joined, try point(-33.501, d.longitude), d],
            datasetID: l.area.id, datasetDigest: l.area.digest, offRoadStart: true)
        let route = try await s.saveRecallOwnerRoute(tripID: l.tripID, startPhotoID: photos[0].photoID, endPhotoID: photos[3].photoID,
            waypoints: [a, d], legs: [leg])
        let workspace = try await s.tripWorkspace(tripID: l.tripID)
        let interval = DateInterval(start: Date(timeIntervalSince1970: 1_781_308_800), end: Date(timeIntervalSince1970: 1_781_568_000))
        let source = try #require(try await s.journalRoutes(workspace: workspace, interval: interval, applyingOwnerRoutes: true)
            .first { $0.ownerRouteID == route.routeID })
        #expect(source.parts.map(\.state) == [.unknown, .inferred])
        #expect(source.parts.first?.geometry == [a, joined])
        let map = try await s.recallMapSnapshot(tripID: l.tripID, includeRoadCandidates: true).map
        let owned = map.layers.filter { $0.ownerRouteID == route.routeID }
        #expect(owned.count == 2 && owned.filter(\.isUnconfirmedLink).count == 1)
    }

    @Test func theDrawnRouteTakesItsTimeOverOnTheMapsAndHandsItBack() async throws {
        let l = try await library(); defer { l.fixture.clean() }
        let s = l.session, photos = l.photos
        let workspace = try await s.tripWorkspace(tripID: l.tripID)
        // The photos 5 minutes and 93 m apart are stays; the one move runs from the second to the third.
        let movement = try #require(workspace.analysis?.movements.first { $0.start == photos[1].time! && $0.end == photos[2].time! })
        // An earlier hand drawing for that move.
        let drawing = try [coordinate(photos[1]), point(-33.4995, 1.0015), coordinate(photos[2])]
        let spec = RecallPinnedRouteSpec(pins: [], ignoredObservationIDs: [], exclusions: [], mode: .walking, provider: .manualDrawing, drawing: drawing)
        let preview = try await s.prepareRecallPinnedRoute(tripID: l.tripID, movementID: movement.id, spec: spec)
        let pinned = try await s.acceptRecallPinnedRoute(preview, pathID: try #require(preview.paths.first).id, reason: "합성 그리기")
        #expect(try await s.activeRecallPinnedRouteID(tripID: l.tripID, movementID: movement.id) == pinned.id)
        let interval = DateInterval(start: Date(timeIntervalSince1970: 1_781_308_800), end: Date(timeIntervalSince1970: 1_781_568_000))
        #expect(try await s.journalRoutes(workspace: workspace, interval: interval, applyingOwnerRoutes: true).contains { $0.reviewID == pinned.id })

        // A drawn route after the move leaves the earlier drawing in place.
        let a = try coordinate(photos[0]), c = try coordinate(photos[2]), d = try coordinate(photos[3])
        let later = try await s.saveRecallOwnerRoute(tripID: l.tripID, startPhotoID: photos[2].photoID, endPhotoID: photos[3].photoID,
            waypoints: [c, d], legs: [.straight(c, d)])
        var routes = try await s.journalRoutes(workspace: workspace, interval: interval, applyingOwnerRoutes: true)
        #expect(routes.contains { $0.reviewID == pinned.id } && routes.contains { $0.ownerRouteID == later.routeID })

        // Over the whole move: roads, no road, roads.
        let m1 = try point(-33.5, 1.001), m2 = try point(-33.5, 1.002)
        let legs = [try roadsLeg(a, m1, in: l.area), .unrouted(m1, m2, mode: .walking), try roadsLeg(m2, d, in: l.area)]
        let whole = try await s.saveRecallOwnerRoute(tripID: l.tripID, startPhotoID: photos[0].photoID, endPhotoID: photos[3].photoID,
            waypoints: [a, m1, m2, d], legs: legs)
        routes = try await s.journalRoutes(workspace: workspace, interval: interval, applyingOwnerRoutes: true)
        #expect(!routes.contains { $0.reviewID == pinned.id })
        let source = try #require(routes.first { $0.ownerRouteID == whole.routeID })
        #expect(source.kind == .pinnedConstraint && source.title == "직접 그린 경로" && source.start == photos[0].time && source.end == photos[3].time)
        #expect(source.parts.map(\.state) == [.inferred, .unknown, .inferred])
        #expect(source.parts.map(\.geometry) == RecallOwnerRoute.simplified(legs).map { Optional($0.geometry) })
        #expect(source.attribution.contains("OpenStreetMap"))
        // The later route lay under the new one: it was retracted by an appended revision.
        #expect(!routes.contains { $0.ownerRouteID == later.routeID })

        let map = try await s.recallMapSnapshot(tripID: l.tripID, includeRoadCandidates: true).map
        let owned = map.layers.filter { $0.ownerRouteID == whole.routeID }
        #expect(owned.count == 3)
        #expect(owned.filter { !$0.isUnconfirmedLink }.allSatisfy { $0.kind == .reviewedHypothesis && $0.manualMode == .walking })
        #expect(owned.filter(\.isUnconfirmedLink).count == 1 && owned.first(where: \.isUnconfirmedLink)?.manualMode == nil)
        #expect(!map.unknownSpans.contains { $0.start >= photos[0].time! && $0.end <= photos[3].time! })
        // Nothing automatic is drawn under it.
        #expect(!map.layers.contains { $0.ownerRouteID == nil && $0.kind != .sampleTrace
            && RecallOwnerRouteCoverage.covers(start: $0.start, end: $0.end, spans: [DateInterval(start: photos[0].time!, end: photos[3].time!)]) })
        let coverage = try await s.recallRouteCoverage(tripID: l.tripID)
        let row = try #require(coverage.records.first { $0.id == movement.id })
        #expect(row.state == .reviewed && row.detail.contains("직접 그린 경로"))

        // Handed back: the earlier drawing is drawn again.
        _ = try await s.retractRecallOwnerRoute(routeID: whole.routeID)
        routes = try await s.journalRoutes(workspace: workspace, interval: interval, applyingOwnerRoutes: true)
        #expect(routes.contains { $0.reviewID == pinned.id } && !routes.contains { $0.ownerRouteID != nil })
        _ = try await s.retractRecallPinnedRoute(id: pinned.id, reason: "지도에서 되돌림")
        #expect(try await s.activeRecallPinnedRouteID(tripID: l.tripID, movementID: movement.id) == nil)
    }

    @Test func theLegsOfADrawnRouteJoinThePhotosOnlyAtItsEndsOnTheMapsAndInTheBook() async throws {
        let l = try await library(); defer { l.fixture.clean() }
        let s = l.session, photos = l.photos
        let a = try coordinate(photos[0]), d = try coordinate(photos[3])
        let m1 = try point(-33.5, 1.001), m2 = try point(-33.5, 1.002)
        let legs = [try roadsLeg(a, m1, in: l.area), .unrouted(m1, m2, mode: .walking), try roadsLeg(m2, d, in: l.area)]
        let route = try await s.saveRecallOwnerRoute(tripID: l.tripID, startPhotoID: photos[0].photoID, endPhotoID: photos[3].photoID,
            waypoints: [a, m1, m2, d], legs: legs)
        let map = try await s.recallMapSnapshot(tripID: l.tripID, includeRoadCandidates: true).map
        let owned = map.layers.filter { $0.ownerRouteID == route.routeID }
        #expect(owned.count == 3)
        // One stretch for the whole route, from its first point to its last.
        let covers = RecallOwnerRouteCoverage.connectorCovers(owned)
        #expect(covers.count == 1 && covers[0].first == a && covers[0].last == d)
        #expect(covers[0].start == photos[0].time && covers[0].end == photos[3].time)
        // Photos only at its two ends: no link, no unknown connection.
        let ends = [photos[0], photos[3]].map { RecallConnectorBuilder.Point(time: $0.time!, coordinate: $0.coordinate!, pinned: false) }
        #expect(RecallConnectorBuilder.connectors(points: ends, covers: covers).isEmpty)
        // In the book: the two road legs solid, the leg no road joined one faint dotted line, nothing else.
        let lines = BookRouteFigure.lines(routes: [], photos: [photos[0], photos[3]], recorded: .init(stored: owned.map(BookRouteFigure.Recorded.Stored.layer)))
        #expect(lines.filter { $0.stroke == .confirmed }.count == 2)
        #expect(lines.filter { $0.stroke == .unknown }.map(\.points) == [[m1, m2]])
        #expect(!lines.contains { $0.stroke == .inferred })
    }

    @Test func aRouteDrawnAgainTakesItsTimeBackFromANewerOneByAppending() async throws {
        let l = try await library(); defer { l.fixture.clean() }
        let s = l.session, photos = l.photos
        let workspace = try await s.tripWorkspace(tripID: l.tripID)
        let a = try coordinate(photos[0]), b = try coordinate(photos[1]), c = try coordinate(photos[2]), d = try coordinate(photos[3])
        let older = try await s.saveRecallOwnerRoute(tripID: l.tripID, startPhotoID: photos[0].photoID, endPhotoID: photos[3].photoID,
            waypoints: [a, d], legs: [.straight(a, d)])
        _ = try await s.retractRecallOwnerRoute(routeID: older.routeID)
        let newer = try await s.saveRecallOwnerRoute(tripID: l.tripID, startPhotoID: photos[1].photoID, endPhotoID: photos[2].photoID,
            waypoints: [b, c], legs: [.straight(b, c)])
        // Drawn again as it was last drawn: the newer route over its time is retracted by an appended row.
        let restored = try await s.restoreRecallOwnerRoute(routeID: older.routeID)
        #expect(restored.routeID == older.routeID && restored.waypoints == [a, d] && !restored.isRetracted)
        #expect(try await s.activeRecallOwnerRoutes(workspace: workspace).map(\.route.routeID) == [older.routeID])
        let history = try await s.recallOwnerRouteHistory(tripID: l.tripID)
        #expect(history.contains { $0.routeID == newer.routeID && $0.isRetracted })
        #expect(history.count == 5)
        // Handed back once more, the newer route stays retracted: nothing comes back unasked.
        _ = try await s.retractRecallOwnerRoute(routeID: older.routeID)
        #expect(try await s.activeRecallOwnerRoutes(workspace: workspace).isEmpty)
        // Restoring a route that is drawn already appends nothing.
        _ = try await s.restoreRecallOwnerRoute(routeID: newer.routeID)
        let count = try await s.recallOwnerRouteHistory(tripID: l.tripID).count
        _ = try await s.restoreRecallOwnerRoute(routeID: newer.routeID)
        #expect(try await s.recallOwnerRouteHistory(tripID: l.tripID).count == count)
    }

    @Test func onlyAMoveNothingReviewedStandsForGivesWayToAPartlyCoveringRoute() {
        let start = Date(timeIntervalSince1970: 1_781_400_000)
        let span = [DateInterval(start: start, end: start.addingTimeInterval(600))]
        #expect(!RecallOwnerRouteCoverage.touches(start: start.addingTimeInterval(599), end: start.addingTimeInterval(1200), spans: span, moreThan: 60))
        #expect(RecallOwnerRouteCoverage.touches(start: start.addingTimeInterval(500), end: start.addingTimeInterval(1200), spans: span, moreThan: 60))
        #expect(!RecallOwnerRouteCoverage.touches(start: start.addingTimeInterval(700), end: start.addingTimeInterval(800), spans: span))
    }
}
