import Foundation
import Testing
@testable import JourneyCore

/// A journey's slice that begins where the movement before it ended, across a stretch a stale fix made
/// look like a stay; and how a slice holding a stale fix placed by its time is measured. Every road and
/// position is made up: a straight road along the equator, photos 20 m north of it.
struct RouteFirstBridgeTests {
    typealias Wiring = RouteFirstWiringTests
    typealias Photo = (seconds: Int, latitude: Double, longitude: Double)
    static let metersPerDegree = 6_371_008.8 * Double.pi / 180
    static let speed = 20.0, west = 400.0

    /// A photo `seconds` after midnight, `meters` east of longitude 1, beside the road.
    static func at(_ seconds: Int, _ meters: Double) -> Photo { (seconds, 0.00018, 1 + meters / metersPerDegree) }
    static func driven(_ seconds: Int) -> Double { west + speed * Double(seconds) }

    /// A drive east at 20 m/s with a photo a minute. From 3:00 the device keeps that fix: five photos
    /// up to 8:00 record it again while the car drives on, until a fresh fix at 8:04 lands 6 km on. The
    /// car then stops for five minutes and drives on from 13:04. `stop` replaces the kept fix with a real
    /// stop at the 3:00 place (photos spread 20 m apart), left at 35 m/s between two stretches at 20 m/s.
    static func staleStay(stop: Bool = false) -> [Photo] {
        var photos = [0, 60, 120, 180].map { at($0, driven($0)) }
        if stop {
            photos += [240, 300, 360, 420, 480, 510].enumerated().map { at($1, driven(180) + Double($0 % 2) * 20) }
            photos += [570, 630, 690].map { at($0, driven(180) + 2_100 + speed * Double($0 - 570)) }
            return photos
        }
        photos += [240, 300, 360, 420, 480].map { at($0, driven(180)) }
        photos.append(at(484, driven(484)))
        photos += [600, 784].map { at($0, driven(484)) }
        photos += [844, 904, 964, 1024].map { at($0, driven(484) + speed * Double($0 - 784)) }
        return photos
    }
    static let area = Wiring.osm(Wiring.road(from: 1.000, to: 1.140))

    /// A new library holding the photos and, with `gpx`, a recorded track of the same day. From `freshFrom`
    /// on, photos come from a second camera: one device keeps its fix while the other has the fresh one.
    /// One device's own readings would show the kept fix (`PhotoFixFusion.heldFixes`, which reads each device
    /// alone) and it would be placed before anything is routed; across two devices it is left to the bridge
    /// here, as long as the second device does not move on while the first still repeats its fix (then
    /// `PhotoFixFusion.staleFixes` places it, as in `aKeptFixTheDriveEndedOnIsPlacedOnTheWay`).
    /// `freshFrom` is when the second camera's photos begin; nil for one camera throughout.
    static func trip(_ photos: [Photo], gpx: String? = nil, freshFrom: Int? = 484) async throws -> Wiring.Trip {
        let camera = { (seconds: Int) in freshFrom.map { seconds >= $0 } == true ? "Second camera" : "Synthetic camera" }
        guard let gpx else { return try await Wiring.trip(photos, camera: camera) }
        let fixture = try ArchiveFixture()
        let helper = PhotoGPSEvidenceTests()
        var files: [URL] = []
        for (index, photo) in photos.enumerated() {
            let time = String(format: "2026:06:14 %02d:%02d:%02d", photo.seconds / 3600, photo.seconds / 60 % 60, photo.seconds % 60)
            files.append(try helper.photo(fixture, String(format: "P%02d.jpg", index), time: time, coordinate: (photo.latitude, photo.longitude),
                camera: camera(photo.seconds)))
        }
        let session = try LibrarySession.create(at: fixture.library, title: "Synthetic photo GPS")
        _ = try await session.reference(folder: fixture.source, minimumAge: 0)
        let ids = try await session.snapshot().photos.map(\.id)
        let file = fixture.root.appendingPathComponent("Track.gpx")
        try Data(gpx.utf8).write(to: file)
        let source = try await session.importEvidence(at: file)
        let saved = try await session.saveTrip(title: "Photo and track trip", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: ids, evidenceSourceIDs: [source.id])
        await session.useRoadAccessCache(at: fixture.root.appendingPathComponent("RoadAccess"))
        let analysis = try await session.analyzeTrip(tripID: saved.trip.id, includePhotoGPS: true)
        return Wiring.Trip(fixture: fixture, session: session, tripID: saved.trip.id, analysis: analysis, files: files)
    }

    /// The movements of the stale-fix scene in time order: the drive, the hop out of the kept fix, the drive after the stop.
    static func movements(_ analysis: TripAnalysis) throws -> (drive: MovementCandidate, through: MovementCandidate, later: MovementCandidate) {
        let moves = analysis.movements.sorted { $0.start < $1.start }
        try #require(moves.count == 3)
        return (moves[0], moves[1], moves[2])
    }

    static func roadLayers(_ trip: Wiring.Trip) async throws -> [RecallMapLayer] {
        try await trip.session.recallPresentation(tripID: trip.tripID).map.map.layers.filter { $0.roadProposalID != nil }
    }

    /// The links the map draws between photos where no line covers them, as the trip map builds them.
    static func links(_ trip: Wiring.Trip) async throws -> [RecallConnector] {
        let presentation = try await trip.session.recallPresentation(tripID: trip.tripID)
        let points = presentation.workspace.photos.compactMap { photo -> RecallConnectorBuilder.Point? in
            guard let time = photo.time, let coordinate = RecallPhotoDisplayPosition.coordinate(of: photo, adjustment: presentation.map.photoPositionAdjustments[photo.id]) else { return nil }
            return .init(time: time, coordinate: coordinate)
        }
        let drawn = presentation.map.map.layers.filter { $0.roadProposalID != nil && !$0.isUnreviewedFlightHop }
        return RecallConnectorBuilder.connectors(points: points, covers: drawn.map {
            .init(start: $0.start, end: $0.end, first: $0.geometry[0], last: $0.geometry[$0.geometry.count - 1])
        })
    }

    // MARK: Bridging

    @Test func aStaleFixThatLooksLikeAStayIsDrivenThrough() async throws {
        let trip = try await Self.trip(Self.staleStay()); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.area, named: "Road.osm")
        let (drive, through, later) = try Self.movements(trip.analysis)
        // The analysis holds a stay where the fix was kept, and no movement for the 5 minutes of it.
        #expect(trip.analysis.visits.contains { $0.start == drive.end && $0.end == through.start })
        let summary = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(summary.confidentJourneys == 2 && summary.pieces == 3)
        let slices = try await trip.slices()
        let first = try #require(slices.first { $0.movementID == drive.id }), bridged = try #require(slices.first { $0.movementID == through.id })
        let after = try #require(slices.first { $0.movementID == later.id })
        #expect(first.routeStart == nil && after.routeStart == nil)
        // The hop's slice begins where the drive's ended and holds the 304 s driven at 20 m/s since.
        #expect(bridged.routeStart == drive.end)
        let road = try #require(bridged.options.first?.path), before = try #require(first.options.first?.path)
        #expect(abs(road.distanceMeters - Self.speed * 304) < 30)
        #expect(GeoMath.distance(before.geometry[before.geometry.count - 1], road.geometry[0]) < 1)
        // The recorded position of the kept fix is not overwritten: it is placed by its time, as an inference.
        let points = try await trip.observations()
        let kept = try #require(points.first { $0.id == through.pointIDs.first })
        #expect(bridged.positionAdjustments?.first { $0.observationID == kept.id }.map { $0.basis == .timeInterpolated && $0.recorded == kept.coordinate } == true)

        // The map draws it as a dashed road over the time it spans: not a flight, and not hidden.
        let layers = try await Self.roadLayers(trip)
        let layer = try #require(layers.first { $0.roadProposalID == bridged.id })
        #expect(layer.kind == .unreviewedHypothesis && layer.start == drive.end && layer.end == through.end && !layer.isUnreviewedFlightHop)
        // Timed from its own first photo, 4 s for 6 km would read as a flight and be hidden.
        let ownTime = RecallMapLayer(id: "own", dayKey: nil, start: through.start, end: through.end, geometry: layer.geometry,
            observationIDs: [], kind: .unreviewedHypothesis, title: "", attribution: "", licenseURL: nil)
        #expect(ownTime.isUnreviewedFlightHop)
        // No faint link is drawn over the stretch as well.
        let links = try await Self.links(trip)
        #expect(!links.contains { $0.kind == .unknown && $0.start < through.end && $0.end > drive.end })
        // Matching again writes nothing.
        let again = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(again.alreadyCurrent && again.rowsWritten == 0)
        #expect(try await trip.slices() == slices)
    }

    @Test func aStretchIsDrivenThroughOnlyWithAStaleFixAtTravelSpeed() {
        typealias Fixture = RouteFirstTests
        let end = Fixture.photo(1, at: 0, 0, 20), again = Fixture.photo(2, at: 1, 0, 20), stop = Fixture.photo(3, at: 100, 15, 20)
        let kept = Fixture.photo(4, at: 200, 0, 20), elsewhere = Fixture.photo(5, at: 150, 400, 20)
        func through(_ meters: Double, _ inside: [TrackObservation], stale: Set<UUID>, mode: RouteFirstMode = .driving) -> Bool {
            RouteFirstRoads.drivesThrough(meters: meters, from: end.timestamp, to: end.timestamp.addingTimeInterval(300), endedAt: end,
                positions: [end] + inside, staleFixes: stale, mode: mode, parameters: .init())
        }
        // 6 km in 5 minutes past the fix the drive ended on, recorded again and then kept: driven through.
        #expect(through(6_000, [again, kept], stale: [kept.id]))
        #expect(through(6_000, [again, stop, kept], stale: [kept.id]))
        // No stale fix: firm positions at one place are a stop, however far the route goes on.
        #expect(!through(6_000, [again, stop], stale: []))
        #expect(!through(6_000, [], stale: []))
        // A firm position somewhere else in the stretch.
        #expect(!through(6_000, [kept, elsewhere], stale: [kept.id]))
        // Slower than vehicle travel: the kept fix followed a stop. Faster than the mode goes: not this route.
        #expect(!through(1_500, [again, kept], stale: [kept.id]))
        #expect(!through(20_000, [again, kept], stale: [kept.id]))
        #expect(!through(6_000, [again, kept], stale: [kept.id], mode: .walking))
        #expect(!through(0, [kept], stale: [kept.id]))
    }

    @Test func aKeptFixTheDriveEndedOnIsPlacedOnTheWay() async throws {
        // As the kept fix, from one device, and the car goes on at 25 m/s after the fresh fix: the first
        // repeats of the fix are not yet known to be stale (the car may still have stood there) and stay firm.
        var photos = Self.staleStay().filter { $0.seconds <= 484 }
        photos.insert(Self.at(181, Self.driven(180)), at: 4)
        photos += [544, 604].map { Self.at($0, Self.driven(484) + 25 * Double($0 - 484)) }
        let trip = try await Self.trip(photos, freshFrom: nil); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.area, named: "Road.osm")
        let workspace = try await trip.session.tripWorkspace(tripID: trip.tripID)
        let plan = RouteFirstJourneys.plan(observations: workspace.observations, visits: trip.analysis.visits)
        let points = try await trip.observations()
        // The repeat at 4:00 is firm. One camera's readings show the last repeat could not be where it
        // says (`PhotoFixFusion.heldFixes`): it is placed on the way, and no stay is left at the kept fix.
        #expect(points[5].timestamp == Date(timeInterval: 240, since: points[0].timestamp) && plan.weak.first { $0.observationID == points[5].id } == nil)
        #expect(points.contains { $0.timestamp == Date(timeInterval: 480, since: points[0].timestamp) && $0.origin == .automaticPhotoPlace })
        #expect(trip.analysis.visits.isEmpty)
        let moves = trip.analysis.movements.sorted { $0.start < $1.start }
        try #require(moves.count == 3)
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        let slices = try await trip.slices()
        // With no stay between them, each movement's slice begins at its own first photo, and the
        // drive is drawn from the first photo to the last as roads: no faint link, no flight.
        #expect(slices.allSatisfy { $0.routeStart == nil })
        let layers = try await Self.roadLayers(trip)
        #expect(!layers.isEmpty && !layers.contains(where: \.isUnreviewedFlightHop))
        let links = try await Self.links(trip)
        #expect(!links.contains { $0.kind == .unknown })
    }

    @Test func aStopTheKeptFixOnlyFollowedIsNotDrivenThrough() async throws {
        // The car stands four minutes at the 3:00 place (firm photos there), then drives off while the
        // device keeps the fix for another minute and a half: 1.3 km in 5 minutes is no drive through.
        // From one device the kept fix is set aside before routing; the bridge's own refusal of a slow
        // stretch is checked by `aStretchIsDrivenThroughOnlyWithAStaleFixAtTravelSpeed`.
        var photos = [0, 60, 120, 180].map { Self.at($0, Self.driven($0)) }
        photos += [200, 300, 400, 420, 460, 500].map { Self.at($0, Self.driven(180)) }
        photos += [510, 570, 630].map { Self.at($0, Self.driven(180) + 1_500 + Self.speed * Double($0 - 510)) }
        let trip = try await Self.trip(photos, freshFrom: nil); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.area, named: "Road.osm")
        // Only the kept fix seconds before the fresh one is set aside, too uncertain to route through;
        // the photos of the stop keep their place.
        let points = try await trip.observations()
        let start = try #require(points.first?.timestamp)
        #expect(!points.contains { $0.timestamp == Date(timeInterval: 500, since: start) })
        #expect([200, 300, 400, 420, 460].allSatisfy { seconds in
            points.contains { $0.timestamp == Date(timeInterval: Double(seconds), since: start) && $0.origin == .photoGPS } })
        let summary = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(summary.pieces >= 2)
        #expect(try await trip.slices().allSatisfy { $0.routeStart == nil })
    }

    @Test func adjacentMovementsAndOtherJourneysAreNotBridged() async throws {
        // Movements that share their boundary photo: each slice begins at its own first photo.
        for photos in [Wiring.drive(), Wiring.drive(stale: true)] {
            let trip = try await Self.trip(photos); defer { trip.fixture.clean() }
            _ = try await trip.importArea(Wiring.osm(Wiring.road()), named: "Road.osm")
            let summary = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
            let slices = try await trip.slices()
            #expect(summary.pieces >= 1 && slices.allSatisfy { $0.routeStart == nil })
            let layers = try await trip.layers()
            for layer in layers {
                let row = try #require(slices.first { $0.id == layer.roadProposalID })
                #expect(layer.start == row.points.first?.timestamp)
            }
        }
        // Two walks either side of an hour's stay are two journeys: the second begins at its own photo.
        let (trip, _, hops, _) = try await Wiring.twoWalks(); defer { trip.fixture.clean() }
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        let slices = try await trip.slices().filter { !$0.options.isEmpty }
        #expect(hops.allSatisfy { hop in slices.contains { $0.movementID == hop.id } } && slices.allSatisfy { $0.routeStart == nil })
    }

    @Test func aRealStopIsNotDrivenThrough() async throws {
        // A five-minute stop of firm photos, left faster than the drive either side: the journey goes on
        // through it (the stop is not kept as an anchor), but no slice takes its time as driving.
        let trip = try await Self.trip(Self.staleStay(stop: true), freshFrom: nil); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.area, named: "Road.osm")
        let workspace = try await trip.session.tripWorkspace(tripID: trip.tripID)
        let plan = RouteFirstJourneys.plan(observations: workspace.observations, visits: trip.analysis.visits)
        #expect(plan.rejectedStays.values.contains(.cruiseThrough) && plan.weak.isEmpty)
        let summary = try #require(try await trip.session.computeRouteFirstRoads(tripID: trip.tripID))
        #expect(summary.pieces >= 2)
        let slices = try await trip.slices()
        #expect(slices.allSatisfy { $0.routeStart == nil })
        let stop = try #require(trip.analysis.visits.first)
        for layer in try await trip.layers() { #expect(!(layer.start < stop.end && layer.end > stop.start)) }
    }

    /// A track record on the road `seconds` after midnight, `meters` east of longitude 1.
    static func trackPoint(_ seconds: Int, _ meters: Double) -> String {
        let time = String(format: "2026-06-14T00:%02d:%02dZ", seconds / 60, seconds % 60)
        return "<trkpt lat='0' lon='\(1 + meters / metersPerDegree)'><time>\(time)</time></trkpt>"
    }

    @Test func aMovementThatIsNotDrawnTakesNoStretch() async throws {
        // Two track records during the hop out of the kept fix: a move with a recorded track of its own
        // keeps what draws it today, so its slice holds no road and no time before it.
        let gpx = "<gpx><trk><trkseg>" + Self.trackPoint(481, Self.driven(481)) + Self.trackPoint(483, Self.driven(483)) + "</trkseg></trk></gpx>"
        let trip = try await Self.trip(Self.staleStay(), gpx: gpx); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.area, named: "Road.osm")
        let moves = trip.analysis.movements.sorted { $0.start < $1.start }
        let drive = try #require(moves.first)
        let hop = try #require(moves.first { $0.start > drive.end && $0.start < Date(timeInterval: 600, since: drive.start) })
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        let slices = try await trip.slices()
        let row = try #require(slices.first { $0.movementID == hop.id })
        #expect(row.options.isEmpty && row.routeStart == nil)
        #expect(slices.allSatisfy { $0.options.isEmpty ? $0.routeStart == nil : true })
        #expect(try await !trip.layers().contains { $0.movementID == hop.id })
    }

    @Test func anOwnersModeForTheHopStillWins() async throws {
        let trip = try await Self.trip(Self.staleStay()); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.area, named: "Road.osm")
        let (_, through, _) = try Self.movements(trip.analysis)
        // The owner says the hop out of the kept fix was a train: no road guess is drawn for it.
        try await trip.session.reviewTripCandidate(tripID: trip.tripID, analysisID: trip.analysis.id, candidateID: through.id,
            decision: .accepted, title: "Synthetic", mode: .rail, reason: "Synthetic mode")
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        #expect(try await !trip.layers().contains { $0.movementID == through.id })
    }

    @Test func aBridgeNeverStartsInsideAnotherMovement() async throws {
        // A recorded track of two records inside the drive's time, on the road beside its photos.
        let gpx = "<gpx><trk><trkseg>" + Self.trackPoint(60, Self.driven(60)) + Self.trackPoint(120, Self.driven(120)) + "</trkseg></trk></gpx>"
        let trip = try await Self.trip(Self.staleStay(), gpx: gpx); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.area, named: "Road.osm")
        let moves = trip.analysis.movements.sorted { $0.start < $1.start }
        let drive = try #require(moves.first), track = try #require(moves.first { $0.start > drive.start && $0.end < drive.end })
        let through = try #require(moves.first { $0.start > drive.end && $0.start < Date(timeInterval: 600, since: drive.start) })
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        let row = try #require(try await trip.slices().first { $0.movementID == through.id })
        // The slice begins where the drive ended, never where the track inside it did.
        #expect(track.end < drive.end && row.routeStart == drive.end)
    }

    // MARK: Carried with an unchanged movement

    @Test func aCarriedBridgeKeepsItsTime() async throws {
        let trip = try await Self.trip(Self.staleStay()); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.area, named: "Road.osm")
        let (drive, through, _) = try Self.movements(trip.analysis)
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        let bridged = try #require(try await trip.slices().first { $0.movementID == through.id && $0.routeStart != nil })
        // The owner pins the last photo of the drive after the stop; the trip is analysed again for that photo.
        let points = try await trip.observations()
        let last = try #require(points.last?.recallPhotoID)
        _ = try await trip.session.setPhotoPlaceAnchor(photoID: last, expectedRevisionID: nil, placeName: "Synthetic stop",
            coordinate: try #require(points.last?.coordinate), radiusMeters: 10, reason: "Synthetic owner pin")
        let next = try await trip.session.analyzeTrip(tripID: trip.tripID, photoEvidence: .exifGPSAndCorrections, recalculatingPhoto: last)
        try #require(next.id != trip.analysis.id)
        let carried = try #require(try await trip.rows().first { $0.analysisID == next.id && $0.carriedFromProposalID == bridged.id })
        #expect(carried.routeStart == drive.end && carried.options.map(\.path.geometry) == bridged.options.map(\.path.geometry))
        // Drawn over the time it spans, as before: not hidden as a flight.
        let layer = try #require(try await Self.roadLayers(trip).first { $0.roadProposalID == carried.id })
        #expect(layer.start == drive.end && !layer.isUnreviewedFlightHop)
    }

    @Test func aBridgeWhoseStretchChangedIsNotCarried() async throws {
        let trip = try await Self.trip(Self.staleStay()); defer { trip.fixture.clean() }
        _ = try await trip.importArea(Self.area, named: "Road.osm")
        let (_, through, _) = try Self.movements(trip.analysis)
        try await trip.session.computeRouteFirstRoads(tripID: trip.tripID)
        let bridged = try #require(try await trip.slices().first { $0.movementID == through.id && $0.routeStart != nil })
        // The owner pins a photo of the stretch itself (one the kept fix recorded) where it was taken.
        let points = try await trip.observations()
        let inside = try #require(points.first { $0.timestamp > bridged.routeStart! && $0.timestamp < through.start }?.recallPhotoID)
        _ = try await trip.session.setPhotoPlaceAnchor(photoID: inside, expectedRevisionID: nil, placeName: "Synthetic place",
            coordinate: try GeoCoordinate(latitude: 0.00018, longitude: 1 + Self.driven(300) / Self.metersPerDegree), radiusMeters: 10, reason: "Synthetic owner pin")
        let next = try await trip.session.analyzeTrip(tripID: trip.tripID, photoEvidence: .exifGPSAndCorrections, recalculatingPhoto: inside)
        try #require(next.id != trip.analysis.id)
        // The stretch is not what the slice was cut for any more: it does not go along with its old time.
        #expect(try await !trip.rows().contains { $0.analysisID == next.id && $0.carriedFromProposalID == bridged.id })
    }

    // MARK: Measuring a slice that holds a stale fix

    /// A route-first walk for the second walk of `twoWalks` along `geometry`, the walk's last photo placed by its time at `placed`.
    static func walk(_ trip: Wiring.Trip, hop: MovementCandidate, points: [TrackObservation], area: NetworkDataset,
                     geometry: [GeoCoordinate], placed: GeoCoordinate) async throws -> RoadRouteProposal {
        let last = try #require(points.last)
        return try await Wiring.slice(trip, hop: hop, points: points, area: area, geometry: geometry,
            moves: [RoadPositionAdjustment(observationID: last.id, recorded: last.coordinate, placed: placed, basis: .timeInterpolated)])
    }

    @Test func aSliceHoldingATimePlacedFixIsMeasuredThroughItsPlace() async throws {
        let (trip, area, hops, ends) = try await Wiring.twoWalks(); defer { trip.fixture.clean() }
        let far = ends[1], start = far[0].coordinate
        func east(_ meters: Double) throws -> GeoCoordinate { try GeoCoordinate(latitude: start.latitude, longitude: start.longitude + meters / Self.metersPerDegree) }
        let seconds = far[1].timestamp.timeIntervalSince(far[0].timestamp)
        // 2 km along the road in a quarter of an hour, the last photo a stale fix placed at its end: a
        // wrinkle against the 890 m between the records, not against the 2 km between the places.
        let along = [start, try east(2_000)]
        #expect(RouteFirstRoads.isWrinkle(roadMeters: Wiring.length(along), straightMeters: RouteFirstRoads.straightMeters(far)))
        #expect(Wiring.length(along) <= RoadRouter.maximumWalkingMetersPerSecond * seconds)
        let fits = try await Self.walk(trip, hop: hops[1], points: far, area: area, geometry: along, placed: try east(2_000))
        try trip.insert(fits)
        #expect(try await trip.layers().contains { $0.roadProposalID == fits.id })
        // A real wrinkle (1.1 km north and back) is still withheld, even with a time-placed fix in the slice.
        let detour = [start, try GeoCoordinate(latitude: 0.010, longitude: 1.034), far[1].coordinate]
        let wrinkled = try await Self.walk(trip, hop: hops[1], points: far, area: area, geometry: detour,
            placed: try GeoCoordinate(latitude: 0, longitude: far[1].coordinate.longitude))
        try trip.insert(wrinkled)
        #expect(try await !trip.layers().contains { $0.roadProposalID == wrinkled.id || $0.roadProposalID == fits.id })
        // So is a road the walk cannot cover in its time (3.5 km in a quarter of an hour), however the fix was placed.
        let far3 = [start, try east(3_500)]
        #expect(Wiring.length(far3) > RoadRouter.maximumWalkingMetersPerSecond * seconds)
        let tooLong = try await Self.walk(trip, hop: hops[1], points: far, area: area, geometry: far3, placed: try east(3_500))
        try trip.insert(tooLong)
        #expect(try await !trip.layers().contains { $0.movementID == hops[1].id })
    }
}
